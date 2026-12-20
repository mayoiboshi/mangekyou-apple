import Foundation
import CryptoKit
import CoreGraphics
import MangekyouCore

struct ImageLayerClockKey: Decodable, Sendable {
    let time: Int32
    let time_control_inputs: [Int32]?
}

struct ImageMemberRecipe: Decodable, Sendable {
    struct MotionCanvasInputs: Decodable, Sendable {
        let width: Int
        let height: Int
    }
    struct FrameReference: Decodable, Sendable {
        let offset: Int
        let length: Int
        let sha256: String
    }
    struct MeshReference: Decodable, Sendable {
        let offset: Int
        let length: Int
        let sha256: String

        func checkedBytes(_ data: Data) throws -> Data {
            guard offset >= 0, offset <= data.count, length > 0, length <= data.count - offset else {
                throw ResourceError.rejected("title_model_member_bounds")
            }
            let member = data.subdata(in: offset..<(offset + length))
            guard member.sha256Hex == sha256 else { throw ResourceError.rejected("title_model_member_identity") }
            return member
        }
    }
    struct MeshBinding: Decodable, Sendable {
        let reference: MeshReference
        let default_textures: [Int: MeshReference]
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
        let model_slots: [Int: MeshBinding]?
        let nested_slots: [Int: DirectNestedMotion]?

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
            let titleChildOffset = (container_sha256 == "7156cb718e6377d36dcab1f6d60917c6f55863496d529a23b88af516faaa3631" &&
                [2277, 1210316, 1479332, 1882561, 5974014].contains(offset)) ||
                (container_sha256 == "f97f2a1fd646cb345654048c0b6e8af4975488c72308ea2d78b331b4e938a996" &&
                [1980, 1456226, 1722712, 5332151].contains(offset))
            let legacyTitleChild = titleChildOffset &&
                parent[parent.startIndex + offset - 81] == 6 &&
                parent.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset - 4, as: UInt32.self)) } == length
            let titleModelPair = (container_sha256 == "564aa009b8359d71ffe98c94188decedd184cafed8a335e99831140da7e02ca3" &&
                length == 1207273 && sha256 == "a70b1d393ee66339b4da7cf9c7e7584f3167000e9066ecd929ec4e2667177526") ||
                (container_sha256 == "733d71984ea70f2f56c358e404e925f8d836672e46833fd431864fa048b6f6f4" &&
                length == 1453381 && sha256 == "32d706acb2f8d9792724fbc78675c3ac72996438d965b69e5c2315008b2377f6")
            let legacyTitleModel = titleModelPair && offset == 615 &&
                parent[parent.startIndex + offset - 81] == 6 &&
                parent.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset - 4, as: UInt32.self)) } == length
            guard directHeader || auditedLegacyParticle || auditedLegacyScreenParticle || legacyTitleChild || legacyTitleModel else {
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
    let imoavi_frame_references: [FrameReference]?
    let motion_canvas_inputs: MotionCanvasInputs?
    struct MotionDurationInputs: Decodable, Sendable { let duration: Int32; let loop_start: Int32 }
    let motion_duration_inputs: MotionDurationInputs?
    struct MotionUpdateThreshold: Decodable, Sendable { let effective_value: Int32 }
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
    let container_sha256: String
    let offset: Int
    let length: Int
    let sha256: String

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
