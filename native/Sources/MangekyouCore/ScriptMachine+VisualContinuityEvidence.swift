import Foundation

extension ScriptMachine {
    package struct VisualContinuityEvidence: Encodable {
        struct Clock: Encodable {
            let animationSpeed: Int32?
            let playbackSpeed: Int32?
            let independent: Bool
            let startTick: Int64?
            let baseHundredths: Int64
            let restoredThreshold: Int64?
            let restoredRemainder: Int64
            let snapshotTick: Int64?
            let layerRemainderBits: UInt32
        }
        package struct Layer: Encodable {
            package let id: UInt64
            let source: ScriptLocation
            let nameSHA256: String?
            let bindings: [OverlayEvidence.Binding]
            let member: Int32?
            let enabled: Bool
            let position: [Int32]
            let offsetBits: [UInt32]?
            let depthOffsetBits: UInt32?
            let opacity: UInt8
            let motionHundredths: Int64?
            let layerTimesSHA256: String?
            let layerTime0: Int32?
            let clock: Clock?
            package let generatorSHA256: [String]
            package let generatorClock: UInt32?
            let filterSHA256: [Int32: String]
            let unapplied: [String]
        }
        let visualTick: Int64
        package let layers: [Layer]
        struct Message: Encodable {
            let id: UInt64
            let textSHA256: String
            let colors: [UInt32]
            let bounds: [Int64]?
        }
        let messages: [Message]
    }

    /// Read-only evidence for a rendered frame at a host input or save boundary.
    package var researchVisualContinuityEvidence: VisualContinuityEvidence {
        let layers = staticImageLayers.sorted { $0.id < $1.id }.compactMap { layer -> VisualContinuityEvidence.Layer? in
            guard let image = storage.images[layer.id] else { return nil }
            var times = Data()
            for value in image.savedLayerTimeSnapshot?.times ?? [] {
                var word = value.littleEndian
                withUnsafeBytes(of: &word) { times.append(contentsOf: $0) }
            }
            let bindings = image.boundImages.sorted { $0.key < $1.key }.map { slot, location in
                OverlayEvidence.Binding(slot: slot, location: location,
                    nameSHA256: image.boundImageNames[slot].map { Data($0.utf8).sha256Hex })
            }
            return .init(id: layer.id, source: layer.resource,
                nameSHA256: image.resourceName.map { Data($0.utf8).sha256Hex }, bindings: bindings,
                member: layer.selectedMember, enabled: image.enabled, position: [layer.x, layer.y, layer.priority],
                offsetBits: layer.generatorPositionOffset.map { [$0.x.bitPattern, $0.y.bitPattern] },
                depthOffsetBits: layer.generatorDepthOffset?.bitPattern,
                opacity: layer.opacity, motionHundredths: image.motionElapsedHundredths(at: storage.visualTicks),
                layerTimesSHA256: times.isEmpty ? nil : times.sha256Hex,
                layerTime0: image.savedLayerTimeSnapshot?.times.first,
                clock: ProcessInfo.processInfo.environment["MANGEKYOU_SOLID_MOTION_AUDIT"] == "1"
                    ? .init(animationSpeed: image.animationSpeed, playbackSpeed: image.playbackSpeed,
                            independent: image.hasIndependentActionClock, startTick: image.motionStartTick,
                            baseHundredths: image.motionElapsedBeforeSpeedChange,
                            restoredThreshold: image.restoredMotionThreshold,
                            restoredRemainder: image.restoredMotionRemainder,
                            snapshotTick: image.savedLayerTimeSnapshot?.visualTick,
                            layerRemainderBits: image.layerClockRemainder.bitPattern) : nil,
                generatorSHA256: image.generatorFilterRequests.map { Data($0.utf8).sha256Hex },
                generatorClock: image.generatorFilterModeClock,
                filterSHA256: image.filterOverrides.mapValues { Data($0.utf8).sha256Hex },
                unapplied: layer.unappliedTransformReasons)
        }
        let messages = messageTextLayers.filter(\.isVisible).map { message in
            VisualContinuityEvidence.Message(id: message.id, textSHA256: Data(message.text.utf8).sha256Hex,
                colors: message.runs.map(\.colorARGB), bounds: message.canvasBounds)
        }.sorted { $0.id < $1.id }
        return .init(visualTick: storage.visualTicks, layers: layers, messages: messages)
    }
}
