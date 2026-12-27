import Foundation

extension ScriptMachine {
    package struct OverlayEvidence: Encodable {
        package struct Binding: Encodable {
            let slot: Int32
            let location: ScriptLocation
            let nameSHA256: String?
        }
        let id: UInt64
        let source: ScriptLocation?
        let sourceNameSHA256: String?
        let filters: [Int32: String]
        let bindings: [Binding]
        let enabled: Bool
        let drawable: Bool
        let member: Int32?
        let visualTick: Int64
        let motionElapsedHundredths: Int64?
        let snapshotTick: Int64?
        let layerTimesSHA256: String?
        let layerTime0: Int32?
        let opacity: UInt8
        let placement: [Int32]?
    }

    /// Read-only state at the actual system capture boundary.
    package var researchOverlayEvidence: [OverlayEvidence] {
        storage.images.compactMap { id, image in
            guard !image.filterOverrides.isEmpty else { return nil }
            var times = Data()
            if let snapshot = image.savedLayerTimeSnapshot {
                for value in snapshot.times {
                    var word = value.littleEndian
                    withUnsafeBytes(of: &word) { times.append(contentsOf: $0) }
                }
            }
            let bindings = image.boundImages.sorted { $0.key < $1.key }.map { slot, location in
                OverlayEvidence.Binding(slot: slot, location: location,
                    nameSHA256: image.boundImageNames[slot].map { Data($0.utf8).sha256Hex })
            }
            return OverlayEvidence(id: id, source: image.resource,
                sourceNameSHA256: image.resourceName.map { Data($0.utf8).sha256Hex },
                filters: image.filterOverrides, bindings: bindings, enabled: image.enabled,
                drawable: image.isDrawable, member: image.selectedMember, visualTick: storage.visualTicks,
                motionElapsedHundredths: image.motionElapsedHundredths(at: storage.visualTicks),
                snapshotTick: image.savedLayerTimeSnapshot?.visualTick,
                layerTimesSHA256: times.isEmpty ? nil : times.sha256Hex,
                layerTime0: image.savedLayerTimeSnapshot?.times.first, opacity: image.presentedOpacity,
                placement: image.placement)
        }.sorted { $0.id < $1.id }
    }
}
