import Foundation

extension ScriptMachine {
    /// Arm a short trace at a caller-supplied script location. The ordinary
    /// interpreter remains unchanged when no valid site is configured.
    package mutating func beginResearchStopDispatchObservation() -> Int? {
        guard let site = researchStopDispatchSite, phase == .waitingForEvent,
              let location = playbackStatus.currentLocation, location.sourceSHA256 == site.source,
              (site.lower...site.upper).contains(location.byteOffset),
              researchStopDispatchLastStep != executedSteps, researchStopDispatchEpisode < 8 else { return nil }
        researchStopDispatchLastStep = executedSteps
        researchStopDispatchEpisode += 1
        researchStopDispatchRemaining = 11
        return researchStopDispatchEpisode
    }

    package var isResearchStopDispatchSite: Bool {
        guard let site = researchStopDispatchSite, phase == .waitingForEvent,
              let location = playbackStatus.currentLocation else { return false }
        return location.sourceSHA256 == site.source && (site.lower...site.upper).contains(location.byteOffset)
    }

    package struct StopDispatchScalarSample: Encodable, Sendable {
        package let nameSHA256: String
        package let value: Int32?
        package let resolvedInteger: Bool
    }

    package var researchStopDispatchScalarSample: StopDispatchScalarSample? {
        guard let name = researchStopDispatchScalarName else { return nil }
        let value = (try? storage.read(name))?.integer
        return .init(nameSHA256: Data(asciiLower(name).utf8).sha256Hex, value: value, resolvedInteger: value != nil)
    }

    mutating func recordResearchStopDispatchStep(_ trace: ScriptTrace) {
        guard researchStopDispatchRemaining > 0 else { return }
        let relative = 12 - researchStopDispatchRemaining
        researchStopDispatchRemaining -= 1
        guard let traceBytes = try? JSONEncoder().encode(trace),
              let traceObject = try? JSONSerialization.jsonObject(with: traceBytes) else { return }
        var fields: [String: Any] = ["episode": researchStopDispatchEpisode, "relative": relative,
            "phase": phase.rawValue, "steps": executedSteps, "trace": traceObject]
        if let scalar = researchStopDispatchScalarSample, let data = try? JSONEncoder().encode(scalar) {
            fields["scalar"] = try? JSONSerialization.jsonObject(with: data)
        }
        guard let bytes = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return }
        FileHandle.standardError.write(Data("stop_dispatch_step=".utf8) + bytes + Data([10]))
    }
}
