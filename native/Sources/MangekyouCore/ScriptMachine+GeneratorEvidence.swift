import Foundation

extension ScriptMachine {
    private struct GeneratorBindingEvidence: Encodable {
        let slot: Int32
        let location: ScriptLocation
        let nameSHA256: String?
    }
    private struct GeneratorStateEvidence: Encodable {
        let handle: UInt64
        let source: ScriptLocation?
        let sourceNameSHA256: String?
        let bindings: [GeneratorBindingEvidence]
        let enabled: Bool
        let drawable: Bool
        let member: Int32?
        let visualTick: Int64
        let observedAssignmentTick: Int64?
        let observedElapsed: Int64?
        let outputWords: [UInt32]?
        let defaultRandomTable: Bool
        let groupClock: UInt32?
        let descriptorSHA256: String?
        let descriptor: String?
        let groupCount: Int
        let layerSnapshotTick: Int64?
        let layerTime0: Int32?
    }
    private func generatorEvidence(_ handle: UInt64, in state: ScriptStorage) -> GeneratorStateEvidence? {
        guard let image = state.images[handle] else { return nil }
        let start = researchGeneratorTracked[handle]
        let descriptor = image.generatorFilterRequests.last
        let digest = descriptor.map { Data($0.utf8).sha256Hex }
        let bindings = image.boundImages.sorted { $0.key < $1.key }.map { slot, location in
            GeneratorBindingEvidence(slot: slot, location: location,
                nameSHA256: image.boundImageNames[slot].map { Data($0.utf8).sha256Hex })
        }
        let outputWords: [UInt32]? = {
            guard let descriptor, V11CameraSaveState.imageFilterInitialClock(descriptor) != nil,
                  let clock = image.generatorFilterModeClock,
                  let record = try? V11CameraSaveState.imageFilterRecord(descriptor, clock: clock,
                      usesDefaultRandomTable: usesDefaultCameraRandomTable) else { return nil }
            return record.withUnsafeBytes { bytes in
                [39, 43, 47].map { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self)) }
            }
        }()
        return .init(handle: handle, source: image.resource,
            sourceNameSHA256: image.resourceName.map { Data($0.utf8).sha256Hex }, bindings: bindings,
            enabled: image.enabled, drawable: image.isDrawable, member: image.selectedMember,
            visualTick: state.visualTicks, observedAssignmentTick: start,
            observedElapsed: start.map { max(0, state.visualTicks - $0) },
            outputWords: outputWords, defaultRandomTable: usesDefaultCameraRandomTable, groupClock: image.generatorFilterModeClock, descriptorSHA256: digest,
            descriptor: researchGeneratorTraceTarget == "*" || digest == researchGeneratorTraceTarget ? descriptor : nil,
            groupCount: image.generatorFilterRequests.count,
            layerSnapshotTick: image.savedLayerTimeSnapshot?.visualTick,
            layerTime0: image.savedLayerTimeSnapshot?.times.first)
    }
    private func generatorFingerprint(_ handle: UInt64, in state: ScriptStorage) -> String {
        guard let image = state.images[handle] else { return "missing" }
        let bindings = image.boundImages.sorted { $0.key < $1.key }.map {
            "\($0.key):\($0.value.sourceSHA256):\($0.value.rangeSHA256)"
        }.joined(separator: "|")
        let filters = image.generatorFilterRequests.joined(separator: "|")
        return "\(image.resource?.sourceSHA256 ?? "-")|\(image.resourceName ?? "-")|\(bindings)|\(image.enabled)|\(image.isDrawable)|\(image.selectedMember ?? -1)|\(filters)"
    }
    mutating func recordResearchGeneratorTransition(record: ScriptRecord, candidate: ScriptStorage) {
        guard let target = researchGeneratorTraceTarget, researchGeneratorEventCount < (target == "*" ? 256 : 96) else { return }
        if target == "*", record.command.map(asciiLower) == "g2",
           let scope = candidate.frames.last?.tableScope, scope.count == 1, let handle = scope.first,
           candidate.images[handle]?.generatorFilterRequests.isEmpty == true,
           storage.images[handle]?.generatorFilterRequests.isEmpty == false {
            researchGeneratorTracked[handle] = candidate.visualTicks
            emitGeneratorEvidence("before_assignment", handle: handle, state: storage, location: record.location)
            emitGeneratorEvidence("after_assignment", handle: handle, state: candidate, location: record.location)
            researchGeneratorFingerprints[handle] = generatorFingerprint(handle, in: candidate)
        }
        if record.command.map(asciiLower) == "g2",
           let scope = candidate.frames.last?.tableScope, scope.count == 1, let handle = scope.first,
           let descriptor = candidate.images[handle]?.generatorFilterRequests.last,
           target == "*" || Data(descriptor.utf8).sha256Hex == target {
            researchGeneratorTracked[handle] = candidate.visualTicks
            emitGeneratorEvidence("before_assignment", handle: handle, state: storage, location: record.location)
            emitGeneratorEvidence("after_assignment", handle: handle, state: candidate, location: record.location)
            researchGeneratorFingerprints[handle] = generatorFingerprint(handle, in: candidate)
        }
        for handle in researchGeneratorFingerprints.keys.sorted() {
            let fingerprint = generatorFingerprint(handle, in: candidate)
            if researchGeneratorFingerprints[handle] != fingerprint {
                emitGeneratorEvidence("binding_change", handle: handle, state: candidate, location: record.location)
                researchGeneratorFingerprints[handle] = fingerprint
            }
        }
    }
    mutating func recordResearchGeneratorSaveBoundary() {
        guard researchGeneratorTraceTarget != nil else { return }
        for handle in researchGeneratorFingerprints.keys.sorted() {
            emitGeneratorEvidence("save_boundary", handle: handle, state: storage, location: playbackStatus.currentLocation)
        }
    }
    package mutating func recordResearchGeneratorRestoreBoundary() {
        guard let target = researchGeneratorTraceTarget else { return }
        for (handle, image) in storage.images.sorted(by: { $0.key < $1.key }) {
            guard target == "*" ? !image.generatorFilterRequests.isEmpty :
                image.generatorFilterRequests.contains(where: { Data($0.utf8).sha256Hex == target }) else { continue }
            emitGeneratorEvidence("restore_boundary", handle: handle, state: storage, location: playbackStatus.currentLocation)
            if target == "*" { researchGeneratorFingerprints[handle] = generatorFingerprint(handle, in: storage) }
        }
    }
    private mutating func emitGeneratorEvidence(_ event: String, handle: UInt64, state: ScriptStorage,
                                                location: ScriptLocation?) {
        guard researchGeneratorEventCount < (researchGeneratorTraceTarget == "*" ? 256 : 96),
              let snapshot = generatorEvidence(handle, in: state) else { return }
        struct Event: Encodable {
            let event: String
            let step: Int
            let location: ScriptLocation?
            let state: GeneratorStateEvidence
        }
        guard let data = try? JSONEncoder().encode(Event(event: event, step: executedSteps,
                                                          location: location, state: snapshot)) else { return }
        researchGeneratorEventCount += 1
        FileHandle.standardError.write(Data("research_generator_evidence=".utf8) + data + Data([10]))
    }
}
