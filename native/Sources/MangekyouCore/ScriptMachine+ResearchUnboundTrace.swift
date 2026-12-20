import Foundation

private let researchUnboundTargetHash = Data("button".utf8).sha256Hex
private let researchUnboundTargetPattern = #"(?i)(?<![A-Za-z0-9_])button(?![A-Za-z0-9_])"#

extension ScriptMachine {
    func researchUnboundBindingOperation(for record: ScriptRecord) -> String? {
        guard researchUnboundDiagnosticEnabled, let raw = record.command else { return nil }
        let operation = asciiLower(raw)
        guard ["var", "gvar", "svar", "del", "scp"].contains(operation),
              record.fields.contains(where: {
                  $0.raw.range(of: researchUnboundTargetPattern, options: .regularExpression) != nil
              }) else { return nil }
        return operation
    }

    func researchUnboundBindingState(in candidate: ScriptStorage) -> [String: Any] {
        let key = Data("button".utf8)
        return [
            "localBound": candidate.frames.last?.locals[key] != nil,
            "globalBound": candidate.global[key] != nil,
            "systemBound": candidate.system[key] != nil,
            "scopeHandles": (candidate.frames.last?.tableScope ?? []).map(String.init),
            "callDepth": candidate.frames.count
        ]
    }

    func researchUnboundBindingPresence(for rawName: String, in candidate: ScriptStorage) -> [String: Any] {
        let key = Data(asciiLower(rawName).utf8)
        return [
            "localBound": candidate.frames.last?.locals[key] != nil,
            "globalBound": candidate.global[key] != nil,
            "systemBound": candidate.system[key] != nil
        ]
    }

    mutating func recordResearchUnboundBindingTransition(record: ScriptRecord, operation: String,
        before: [String: Any], after: [String: Any], outcome: String) {
        recordResearchUnboundDiagnosticEvent([
            "event": "binding_step",
            "operation": operation,
            "outcome": outcome,
            "nameSHA256": researchUnboundTargetHash,
            "sourceFile": record.location.sourceFile,
            "sourceSHA256": record.location.sourceSHA256,
            "lineNumber": record.location.lineNumber,
            "byteOffset": record.location.byteOffset,
            "before": before,
            "after": after
        ])
    }

    mutating func recordResearchUnboundDiagnosticEvent(_ fields: [String: Any]) {
        guard researchUnboundDiagnosticEnabled else { return }
        researchUnboundDiagnosticSequence += 1
        guard researchUnboundDiagnosticEmitted < 128 else {
            researchUnboundDiagnosticOmitted += 1
            return
        }
        var event = fields
        event["ordinal"] = researchUnboundDiagnosticSequence
        event["step"] = executedSteps
        guard let data = try? JSONSerialization.data(withJSONObject: event, options: [.sortedKeys]) else {
            researchUnboundDiagnosticOmitted += 1
            return
        }
        FileHandle.standardError.write(Data("research_unbound_scalar_event=".utf8) + data + Data([10]))
        researchUnboundDiagnosticEmitted += 1
    }

    package mutating func flushResearchUnboundScalarDiagnostics() {
        guard researchUnboundDiagnosticEnabled, !researchUnboundDiagnosticSummaryWritten else { return }
        researchUnboundDiagnosticSummaryWritten = true
        let summary: [String: Any] = [
            "targetSHA256": researchUnboundTargetHash,
            "eventCount": researchUnboundDiagnosticEmitted,
            "omittedCount": researchUnboundDiagnosticOmitted,
            "eventLimit": 128
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys]) else { return }
        FileHandle.standardError.write(Data("research_unbound_scalar_event_summary=".utf8) + data + Data([10]))
    }
}
