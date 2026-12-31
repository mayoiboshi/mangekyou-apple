import Foundation

extension ScriptMachine {
    package enum SavedDisplayPreview: Sendable {
        case externalImage(Data, SaveStatePrefix.DisplaySummary.Reload.Transform)
        case rectangle(SaveStatePrefix.DisplaySummary.ProceduralRect)
        case capturedSurface(Data)
    }

    package struct SavedDisplayDraw: Encodable, Sendable {
        package var interfaceBackgroundPreviews: [ScriptLocation]? = nil
        package var status: EvidenceStatus
        let width: Int?
        let height: Int?
        let pixelSHA256: String?
        package var issue: String?

        package struct OmittedLayer: Encodable, Sendable {
            let resource: ScriptLocation
            let reason: String

            package init(resource: ScriptLocation, reason: String) {
                self.resource = resource
                self.reason = reason
            }
        }

        let omittedLayers: [OmittedLayer]?
        let textIssues: [UInt64: String]?
        package struct Coverage: Encodable, Sendable {
            let rasterLayers: Int
            let motionLayers: Int
            let staticInterfaceFallbacks: Int
            let nonDrawingLayers: Int
            let nonDrawingReasons: [String: Int]
            let textLayers: Int
            let textLayersWithoutCoverage: Int
            let pendingButtonTextProjectionCandidates: Int

            package init(rasterLayers: Int, motionLayers: Int, staticInterfaceFallbacks: Int, nonDrawingLayers: Int,
                         nonDrawingReasons: [String: Int],
                         textLayers: Int, textLayersWithoutCoverage: Int,
                         pendingButtonTextProjectionCandidates: Int = 0) {
                self.rasterLayers = rasterLayers
                self.motionLayers = motionLayers
                self.staticInterfaceFallbacks = staticInterfaceFallbacks
                self.nonDrawingLayers = nonDrawingLayers
                self.nonDrawingReasons = nonDrawingReasons
                self.textLayers = textLayers
                self.textLayersWithoutCoverage = textLayersWithoutCoverage
                self.pendingButtonTextProjectionCandidates = pendingButtonTextProjectionCandidates
            }
        }

        package var coverage: Coverage? = nil
        package var sceneVideoCandidateTicks: [Int32]? = nil
        package var savedLayerTimeCandidateCount: Int? = nil
        package struct SavedLayerTimeSample: Encodable, Sendable {
            let resource: ScriptLocation
            let selectedMember: Int32
            let keyOffsets: [Int]
            let advanceDelta: Int32?
            let advancedTimeSHA256: String?
            let advancedAuxiliarySHA256: String?
            package init(resource: ScriptLocation, selectedMember: Int32, keyOffsets: [Int],
                         advanceDelta: Int32? = nil, advancedTimeSHA256: String? = nil,
                         advancedAuxiliarySHA256: String? = nil) {
                self.resource = resource
                self.selectedMember = selectedMember
                self.keyOffsets = keyOffsets
                self.advanceDelta = advanceDelta
                self.advancedTimeSHA256 = advancedTimeSHA256
                self.advancedAuxiliarySHA256 = advancedAuxiliarySHA256
            }
        }
        package var savedLayerTimeSamples: [SavedLayerTimeSample]? = nil
        package struct ClippedRaster: Encodable, Sendable {
            let resource: ScriptLocation
            let scriptPosition: SIMD2<Int32>
            let alignmentPercent: SIMD2<Int32>
            let scalePercent: SIMD2<Int32>
            let origin: SIMD2<Double>
            let size: SIMD2<Double>

            package init(layer: StaticImageLayer, alignmentPercent: SIMD2<Int32>,
                         origin: SIMD2<Double>, size: SIMD2<Double>) {
                resource = layer.resource
                scriptPosition = SIMD2(layer.x, layer.y)
                self.alignmentPercent = alignmentPercent
                scalePercent = SIMD2(layer.scaleXPercent, layer.scaleYPercent)
                self.origin = origin
                self.size = size
            }
        }
        package var clippedRasters: [ClippedRaster]? = nil
        package struct UncoveredMotion: Encodable, Sendable {
            let resource: ScriptLocation
            let member: Int32
            let ticks: Int32
            let drawOffsets: [Int]

            package init(resource: ScriptLocation, member: Int32, ticks: Int32, drawOffsets: [Int]) {
                self.resource = resource
                self.member = member
                self.ticks = ticks
                self.drawOffsets = drawOffsets
            }
        }
        package var uncoveredMotions: [UncoveredMotion]? = nil
        package var transitionMidpointSHA256: String? = nil
        var transitionEndpointSHA256: [String]? = nil
        struct TransitionTiming: Encodable, Sendable {
            let duration: Int32
            let mode: UInt8?
            let power: Int32?
            let capturePriority: Int32
            let fadePriority: Int32?
            let sampleTicks: [Int32]?
            let sampleTimingStatus: EvidenceStatus
        }
        var transitionTiming: TransitionTiming? = nil
        var issueForTransitionPreview: String? = nil

        package init(status: EvidenceStatus, width: Int? = nil, height: Int? = nil,
                     pixelSHA256: String? = nil, issue: String? = nil,
                     omittedLayers: [OmittedLayer]? = nil, textIssues: [UInt64: String]? = nil) {
            self.status = status
            self.width = width
            self.height = height
            self.pixelSHA256 = pixelSHA256
            self.issue = issue
            self.omittedLayers = omittedLayers
            self.textIssues = textIssues
        }
    }

    public func savedTextureBytes(_ source: ScriptLocation) -> Data? { storage.savedTextureData[source] }

    package var savedCapturedDisplay: Data? {
        if case .capturedSurface(let bytes) = savedDisplayPreview { return bytes }
        return nil
    }
    package var verifiedEmptyImageResourceCounts: (total: Int, active: Int) {
        guard let boundary = saveResumeBoundary else { return (0, 0) }
        let emptyOffsets = Set((boundary.savedImageResourceChecks ?? []).compactMap { check in
            check.resource.resolution == "empty_filename_and_no_serialized_texture_slots"
                ? check.objectDecodedOffset : nil
        })
        let active = (boundary.savedImageVisibility ?? []).count {
            $0.drawGate != 0 && $0.enableFlag != 0 && emptyOffsets.contains($0.objectDecodedOffset)
        }
        return (emptyOffsets.count, active)
    }

    package var savedOverlapPreviewSurface: Data? {
        guard storage.fadeInMode == 0, (storage.fadeInDuration ?? 0) > 0,
              storage.fadeInRule == nil, storage.fadeInAnimation == nil,
              storage.fadeTransform == [0, 0, 100, 100, 0] else { return nil }
        return replayEffectSurface
    }

    package var savedCaptureIsBound: Bool { replayEffectSurface != nil }
    package var savedCaptureFade: (priority: Int32, opacity: UInt8)? {
        guard savedOverlapPreviewSurface != nil else { return nil }
        return linearSceneOverlap
    }
    public var linearSceneOverlap: (priority: Int32, opacity: UInt8)? {
        guard storage.fadeInMode == 0, let duration = storage.fadeInDuration, duration > 0,
              storage.fadeInRule == nil, storage.fadeInAnimation == nil,
              storage.fadeTransform == [0, 0, 100, 100, 0],
              let priority = storage.effectCapturePriority, storage.fadeInPriority == priority,
              storage.fadeTiming?.mode == 1, storage.fadeTiming?.power == 100,
              let start = storage.fadeInStartTick else { return nil }
        let remaining = Int64(duration) - (storage.visualTicks - start)
        guard remaining > 0 else { return nil }
        return (priority, UInt8(remaining * 255 / Int64(duration)))
    }
}
