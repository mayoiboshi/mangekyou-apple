import Foundation
import CryptoKit
import CoreGraphics
import MangekyouCore

struct ImageLayerClockKey: Decodable, Sendable {
    let time: Int32
    let time_control_inputs: [Int32]?

    init(time: Int32, timeControlInputs: [Int32]?) {
        self.time = time
        self.time_control_inputs = timeControlInputs
    }
}

struct ImageMemberRecipe: Decodable, Sendable {
    struct MotionCanvasInputs: Decodable, Sendable {
        let width: Int
        let height: Int

        init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }
    struct FrameReference: Decodable, Sendable {
        let offset: Int
        let length: Int
        let sha256: String

        init(offset: Int, length: Int, sha256: String) {
            self.offset = offset
            self.length = length
            self.sha256 = sha256
        }
    }
    struct DirectNestedMotion: Decodable, Sendable {
        let container_sha256: String
        let offset: Int
        let length: Int
        let sha256: String
        let duration: Int32
        let loop_start: Int32
        let timelines: [Int: [[ScriptImageRecipe.MotionKey]]]
        let canvas: MotionCanvasInputs?
        let image_anchor_words: [UInt32]?
        let nested_slots: [Int: DirectNestedMotion]?

        init(containerSHA256: String,
             offset: Int,
             length: Int,
             sha256: String,
             duration: Int32,
             loopStart: Int32,
             timelines: [Int: [[ScriptImageRecipe.MotionKey]]],
             canvas: MotionCanvasInputs?,
             imageAnchorWords: [UInt32]?,
             nestedSlots: [Int: DirectNestedMotion]?) {
            self.container_sha256 = containerSHA256
            self.offset = offset
            self.length = length
            self.sha256 = sha256
            self.duration = duration
            self.loop_start = loopStart
            self.timelines = timelines
            self.canvas = canvas
            self.image_anchor_words = imageAnchorWords
            self.nested_slots = nestedSlots
        }

        func boundPayload(_ parent: Data, location: ScriptLocation) throws -> Data {
            guard container_sha256 == location.rangeSHA256, offset >= 22, offset <= parent.count,
                  length > 0, length <= parent.count - offset else {
                throw ResourceError.rejected("nested_motion_child_unresolved")
            }
            let directHeader = parent[parent.startIndex + offset - 22] == 6 &&
                parent[parent.startIndex + offset - 9] == 0
            let auditedLegacyParticle = container_sha256 == "a5f0fb4e66b1f91d0c59d19e3117a7b174dd2a51fdcd690038425b544e38367b" &&
                offset == 591 && length == 23305 &&
                sha256 == "e06429d83f0dd72c7c1d1df3d1b928cae2ef6b9a83020a77f9f69b1d60a54616" &&
                parent[parent.startIndex + 510] == 6
            let auditedLegacyScreenParticle = container_sha256 == "03128957ebe27935b7189549f42e8300e4184c8bb72ee38b0bf948b5c80c3bbc" &&
                offset == 536 && length == 33564 &&
                sha256 == "72a5a31367f6dc79502788d5137b9910f0b17dbdd4d47411b2d9f0090f5b102b" &&
                parent[parent.startIndex + 455] == 6
            guard directHeader || auditedLegacyParticle || auditedLegacyScreenParticle else {
                throw ResourceError.rejected("nested_motion_child_unresolved")
            }
            let bytes = parent.subdata(in: offset..<offset + length)
            guard ImageMemberRecipe.digest(bytes) == sha256 else {
                throw ResourceError.rejected("nested_motion_child_unresolved")
            }
            return bytes
        }

        // 0x5837b4 wraps the child time before recursive queue submission.
        func wrappedTick(_ value: Int32) throws -> Int32 {
            guard duration > 0, value >= loop_start else { return value }
            let period = Int64(duration) - Int64(loop_start)
            let divisor = period >= 1 ? period : Int64(duration)
            let wrapped = Int64(loop_start) + (Int64(value) - Int64(loop_start)) % divisor
            guard let tick = Int32(exactly: wrapped) else {
                throw ResourceError.rejected("nested_motion_clock_out_of_range")
            }
            return tick
        }
    }
    let second_title_scene: SecondTitleScene?
    let imoavi_frame_references: [FrameReference]?
    let motion_canvas_inputs: MotionCanvasInputs?
    struct MotionDurationInputs: Decodable, Sendable {
        let duration: Int32
        let loop_start: Int32

        init(duration: Int32, loopStart: Int32) {
            self.duration = duration
            self.loop_start = loopStart
        }
    }
    let motion_duration_inputs: MotionDurationInputs?
    struct MotionUpdateThreshold: Decodable, Sendable {
        let effective_value: Int32

        init(effectiveValue: Int32) {
            self.effective_value = effectiveValue
        }
    }
    let motion_update_threshold: MotionUpdateThreshold?
    let name: String?
    let format: String?
    let width: Int?
    let height: Int?
    let motion_name_candidates: [String]?
    let non_drawing_motion_indices: [Int32]?
    let motion_key_types: [Int: [Int32]]?
    let motion_layer_flags: [Int: [UInt8]]?
    let motion_clock_timelines: [Int: [[ImageLayerClockKey]]]?
    let image_slot: Int?
    let image_anchor_words: [UInt32]?
    let motion_timelines: [Int: [[ScriptImageRecipe.MotionKey]]]?
    let partial_motion_timelines: [Int: [[ScriptImageRecipe.MotionKey]]]?
    let direct_nested_motion_slots: [Int: DirectNestedMotion]?
    let extended_scalar_values: [Int: Int32]?
    let memo_lines: [String]?
    let container_sha256: String
    let offset: Int
    let length: Int
    let sha256: String

    init(containerSHA256: String,
         offset: Int,
         length: Int,
         sha256: String,
         format: String?,
         name: String? = nil,
         width: Int? = nil,
         height: Int? = nil,
         imageSlot: Int? = nil,
         imageAnchorWords: [UInt32]? = nil,
         imoaviFrameReferences: [FrameReference]? = nil,
         motionCanvasInputs: MotionCanvasInputs? = nil,
         motionDurationInputs: MotionDurationInputs? = nil,
         motionUpdateThreshold: MotionUpdateThreshold? = nil,
         motionNameCandidates: [String]? = nil,
         nonDrawingMotionIndices: [Int32]? = nil,
         motionKeyTypes: [Int: [Int32]]? = nil,
         motionLayerFlags: [Int: [UInt8]]? = nil,
         motionClockTimelines: [Int: [[ImageLayerClockKey]]]? = nil,
         motionTimelines: [Int: [[ScriptImageRecipe.MotionKey]]]? = nil,
         partialMotionTimelines: [Int: [[ScriptImageRecipe.MotionKey]]]? = nil,
         directNestedMotionSlots: [Int: DirectNestedMotion]? = nil,
         extendedScalarValues: [Int: Int32]? = nil,
         memoLines: [String]? = nil,
         secondTitleScene: SecondTitleScene? = nil) {
        self.container_sha256 = containerSHA256
        self.offset = offset
        self.length = length
        self.sha256 = sha256
        self.format = format
        self.name = name
        self.width = width
        self.height = height
        self.image_slot = imageSlot
        self.image_anchor_words = imageAnchorWords
        self.imoavi_frame_references = imoaviFrameReferences
        self.motion_canvas_inputs = motionCanvasInputs
        self.motion_duration_inputs = motionDurationInputs
        self.motion_update_threshold = motionUpdateThreshold
        self.motion_name_candidates = motionNameCandidates
        self.non_drawing_motion_indices = nonDrawingMotionIndices
        self.motion_key_types = motionKeyTypes
        self.motion_layer_flags = motionLayerFlags
        self.motion_clock_timelines = motionClockTimelines
        self.motion_timelines = motionTimelines
        self.partial_motion_timelines = partialMotionTimelines
        self.direct_nested_motion_slots = directNestedMotionSlots
        self.extended_scalar_values = extendedScalarValues
        self.memo_lines = memoLines
        self.second_title_scene = secondTitleScene
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func payload(_ data: Data) throws -> Data {
        guard Self.digest(data) == container_sha256, offset >= 0, length > 0,
              offset <= data.count, length <= data.count-offset else {
            throw ResourceError.rejected("abmp_image_member_range")
        }
        let member = data.subdata(in: offset..<offset+length)
        guard Self.digest(member) == sha256 else { throw ResourceError.rejected("abmp_image_member_identity") }
        return member
    }
}
