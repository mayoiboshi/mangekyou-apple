import Foundation

extension ScriptMachine {
    private struct GradientState: Encodable {
        let source: ScriptLocation?
        let bindings: [OverlayEvidence.Binding]
        let filters: [Int32: String]
        let enabled: Bool
        let drawable: Bool
        let member: Int32?
        let visualTick: Int64
        let motionHundredths: Int64?
        let layerTime0: Int32?
    }

    private func gradientState(_ handle: UInt64, in state: ScriptStorage) -> GradientState? {
        guard let image = state.images[handle] else { return nil }
        let bindings = image.boundImages.sorted { $0.key < $1.key }.map { slot, location in
            OverlayEvidence.Binding(slot: slot, location: location,
                nameSHA256: image.boundImageNames[slot].map { Data($0.utf8).sha256Hex })
        }
        return .init(source: image.resource, bindings: bindings,
            filters: image.filterOverrides.mapValues { Data($0.utf8).sha256Hex },
            enabled: image.enabled, drawable: image.isDrawable, member: image.selectedMember,
            visualTick: state.visualTicks, motionHundredths: image.motionElapsedHundredths(at: state.visualTicks),
            layerTime0: image.savedLayerTimeSnapshot?.times.first)
    }

    private func gradientFingerprint(_ handle: UInt64, in state: ScriptStorage) -> String {
        guard let image = state.images[handle] else { return "missing" }
        let bindings = image.boundImages.sorted { $0.key < $1.key }.map { slot, location in
            "\(slot):\(location.sourceSHA256):\(location.rangeSHA256):\(image.boundImageNames[slot] ?? "-")"
        }.joined(separator: "|")
        let filters = image.filterOverrides.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: "|")
        return "\(image.resource?.sourceSHA256 ?? "-")|\(bindings)|\(filters)|\(image.enabled)|\(image.isDrawable)|\(image.selectedMember ?? -1)"
    }

    private mutating func emitGradientTransition(_ kind: String, handle: UInt64, before: ScriptStorage,
                                                  after: ScriptStorage, location: ScriptLocation?) {
        guard researchGradientEventCount < 256 else { return }
        struct Evidence: Encodable {
            let kind: String
            let handle: UInt64
            let step: Int
            let location: ScriptLocation?
            let before: GradientState?
            let after: GradientState?
        }
        let event = Evidence(kind: kind, handle: handle, step: executedSteps + 1, location: location,
                             before: gradientState(handle, in: before), after: gradientState(handle, in: after))
        guard let data = try? JSONEncoder().encode(event) else { return }
        researchGradientEventCount += 1
        FileHandle.standardError.write(Data("research_gradient_evidence=".utf8) + data + Data([10]))
    }

    package mutating func recordResearchGradientRestoreBoundary() {
        guard researchGradientTraceEnabled else { return }
        for (handle, image) in storage.images.sorted(by: { $0.key < $1.key }) {
            guard image.filterOverrides.values.contains(where: ImageGradientOverlayCandidate.supports),
                  image.resource?.sourceSHA256 == ImageGradientOverlayCandidate.containerSHA256 else { continue }
            researchGradientFingerprints[handle] = gradientFingerprint(handle, in: storage)
            emitGradientTransition("restore", handle: handle, before: storage, after: storage,
                                   location: playbackStatus.currentLocation)
        }
    }

    mutating func recordResearchGradientTransition(record: ScriptRecord, candidate: ScriptStorage) {
        guard researchGradientTraceEnabled, researchGradientEventCount < 256 else { return }
        for handle in researchGradientFingerprints.keys.sorted() {
            let next = gradientFingerprint(handle, in: candidate)
            guard next != researchGradientFingerprints[handle] else { continue }
            emitGradientTransition("change", handle: handle, before: storage, after: candidate, location: record.location)
            researchGradientFingerprints[handle] = next
        }
    }
}
