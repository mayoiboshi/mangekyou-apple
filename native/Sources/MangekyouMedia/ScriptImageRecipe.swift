import Foundation
import CryptoKit
import CoreGraphics
import MangekyouCore

public struct ScriptImageRecipe: Decodable, Sendable {
    let entriesByContainer: [String: [ImageMemberRecipe]]

    let texturesByContainer: [String: [Int: ImageMemberRecipe]]
    let validTimelines: [String: [Int: [[MotionKey]]]]
    let validClockTimelines: [String: [Int: [[ImageLayerClockKey]]]]

    private final class DimensionsCache: @unchecked Sendable {
        final class Entry {
            let dimensions: (Int, Int, Int)

            init(_ dimensions: (Int, Int, Int)) {
                self.dimensions = dimensions
            }
        }

        let entries: NSCache<NSString, Entry> = {
            let cache = NSCache<NSString, Entry>()
            cache.countLimit = 4096
            cache.totalCostLimit = 1024 * 1024
            return cache
        }()
    }

    package struct MessageAlphaTextureBinding: Encodable, Sendable {
        package let imageSlot: Int
        package let name: String?
        package let messageAlphaSlots: [Int]
    }

    private let dimensionsCache = DimensionsCache()

    public init() {
        entriesByContainer = [:]
        validTimelines = [:]
        validClockTimelines = [:]
        texturesByContainer = [:]
    }

    public init(from decoder: Decoder) throws {
        let entries = try decoder.singleValueContainer().decode([ImageMemberRecipe].self)
        let grouped = Dictionary(grouping: entries, by: \.container_sha256)
        entriesByContainer = grouped
        validClockTimelines = grouped.compactMapValues { members in
            members.first { $0.motion_clock_timelines != nil }?.motion_clock_timelines?.filter { _, layers in
                (1...256).contains(layers.count) && layers.allSatisfy { layer in
                    (1...255).contains(layer.count) && (layer.first?.time ?? -1) >= 0 &&
                        zip(layer, layer.dropFirst()).allSatisfy { $0.time < $1.time } &&
                        layer.allSatisfy { $0.time_control_inputs?.count == 4 }
                }
            }
        }
        texturesByContainer = grouped.mapValues { members in
            var unique: [Int: ImageMemberRecipe] = [:]
            var ambiguous: Set<Int> = []
            for member in members {
                guard let slot = member.image_slot, slot >= 0, !ambiguous.contains(slot) else { continue }
                if unique.updateValue(member, forKey: slot) != nil {
                    unique.removeValue(forKey: slot)
                    ambiguous.insert(slot)
                }
            }
            return unique
        }
        validTimelines = grouped.compactMapValues { members in
            members.first { $0.motion_timelines != nil }?.motion_timelines?.filter { _, layers in
                (1...256).contains(layers.count) && layers.allSatisfy { layer in
                    (1...255).contains(layer.count) && (layer.first?.time ?? -1) >= 0 &&
                        zip(layer, layer.dropFirst()).allSatisfy { $0.time < $1.time }
                }
            }
        }
    }

    public func motionKeyTypes(_ container: ScriptLocation, selectedMember: Int32) -> [Int32]? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256 else { return nil }
        return entriesByContainer[container.sourceSHA256]?.first(where: {
            $0.motion_key_types != nil
        })?.motion_key_types?[Int(selectedMember)]
    }

    public func embeddedTexture(_ container: ScriptLocation, slot: Int32) -> (name: String, hasZeroAnchorOffset: Bool, size: CGSize?, location: ScriptLocation)? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              let member = texturesByContainer[container.sourceSHA256]?[Int(slot)],
              let name = member.name else { return nil }
        let size: CGSize?
        if let width = member.width, let height = member.height,
           (1...8192).contains(width), (1...8192).contains(height) {
            size = CGSize(width: width, height: height)
        } else {
            size = nil
        }
        let location = ScriptLocation(sourceFile: container.sourceFile, sourceSHA256: container.sourceSHA256,
            byteOffset: member.offset, byteLength: member.length, rangeSHA256: member.sha256, lineNumber: 1)
        return (name, member.image_anchor_words == [0, 0, 0], size, location)
    }

    package func hasTinyAnchorOffsetCandidate(_ container: ScriptLocation, slot: Int32) -> Bool {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              let words = texturesByContainer[container.sourceSHA256]?[Int(slot)]?.image_anchor_words else { return false }
        return Self.isTinyAnchorOffsetCandidate(words)
    }

    static func isTinyAnchorOffsetCandidate(_ words: [UInt32]) -> Bool {
        words.count == 3 && words.contains(where: { $0 != 0 }) && words.allSatisfy {
            let value = Float(bitPattern: $0)
            return value.isFinite && abs(value) <= 1e-30
        }
    }

    package func hasNamedMessageSurface(_ container: ScriptLocation) -> Bool {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256 else { return false }
        return entriesByContainer[container.sourceSHA256]?.contains {
            $0.name?.lowercased().hasPrefix("*messurface") == true
        } == true
    }

    package func messageAlphaTextureBindings(_ container: ScriptLocation) -> [MessageAlphaTextureBinding] {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              let members = entriesByContainer[container.sourceSHA256] else { return [] }
        return members.compactMap { member in
            guard let imageSlot = member.image_slot, let slots = member.message_alpha_slots, !slots.isEmpty else {
                return nil
            }
            return .init(imageSlot: imageSlot, name: member.name, messageAlphaSlots: slots)
        }
    }

    package var hasSnowWindowCameraFilterProfile: Bool {
        let containerSHA = "19eacc32755b0f71334e17fac78e5bcf261e022e6f6031a4042c85618686d463"
        guard let members = entriesByContainer[containerSHA],
              members.contains(where: {
                  $0.name == "*MesAlpha.png" && $0.offset == 1185 && $0.length == 82499 &&
                  $0.sha256 == "dae159d3d9a5d814a7c1d11b7b217f5c53243fc56ac27d54a78a595a308a8834" &&
                  $0.image_slot == 0 && $0.width == 1920 && $0.height == 199 &&
                  $0.message_alpha_slots == [0]
              }),
              members.contains(where: {
                  $0.name == "*MesSurface.png" && $0.offset == 83828 && $0.length == 470 &&
                  $0.sha256 == "3c57ab5bb02f68205352b69510a9706e218a430a40fffc4204aa1a2fca52bb0f" &&
                  $0.image_slot == 1 && $0.width == 300 && $0.height == 50
              }) else { return false }
        return true
    }

    public struct MotionKey: Decodable, Sendable {
        public struct DualTextureRawInputs: Decodable, Sendable {
            public let layout: String
            public let output_b1: Int32
            public let output_ac: Int32
            public let output_b2: Int32
            public let key_c8: Int32
            public let key_cc: Int32
        }
        public let time: Int32
        public let type: Int32
        public let offset: Int
        public let dual_texture_raw_inputs: DualTextureRawInputs?
        public internal(set) var sampledDualTransferValue: Int32?
        let blend: Int32?
        let sampling: UInt8?
        let type1_color_inputs: [UInt32]?
        let type11_color_inputs: [Int32]?
        public let texture_numbers: [Int32]?
        public let source_areas: [[Int32]]?
        public let transform_fields: [String: Int32]?
        private let anchor_ratio_inputs: [Int32]?
        public var literalAnchorRatio: (x: Double, y: Double)? {
            guard let anchor_ratio_inputs, anchor_ratio_inputs.count == 2,
                  anchor_ratio_inputs.allSatisfy({ (-32768...32767).contains($0) }) else { return nil }
            return (Double(anchor_ratio_inputs[0]) / 100, Double(anchor_ratio_inputs[1]) / 100)
        }
        public let literal_opacity_input: UInt8?
        let opacity_mode_input: UInt8?
        let message_alpha_layer: Bool?
        let source_area_mode_input: UInt8?
        let source_area_interpolation_flag: Bool?
        let source_area_strength_input: Int32?
        let position_mode_input: UInt8?
        let position_strength_input: Int32?
        let time_control_inputs: [Int32]?
        struct NestedMotionInput: Decodable, Sendable {
            let action: Int32
            let mode: UInt8
            let value: Int32

            var isLiteralTime: Bool { (0..<0x10000000).contains(value) }
        }
        let nested_motion_input: NestedMotionInput?
        let child_time_endpoint: Int32?
        let nested_literal_draw_state: Bool?
        let nested_literal_draw_state_at_key: Bool?
        var sampledNestedDrawStateIsLiteral = false
        struct NestedColorCurve: Decodable, Sendable {
            let mode: UInt8
            let strength: Int32
            let additive: UInt32
            let multiplier: UInt32
            let transfer: Int32?
        }
        let nested_color_curve: NestedColorCurve?
        let nested_mask_mode: UInt32?
        let type20_input: Type20Motion.Input?
        var sampledType20Input: Type20Motion.Input?
        let particle_raster_mode: Type20Motion.RasterMode?
        var sampledParticlePose: Type20Motion.Pose?
        var sampledNestedColors: (additive: UInt32, multiplier: UInt32)?
        var sampledNestedMotionTick: Int32?
        var sampledTranslation: (x: Double, y: Double)?
        var sampledTranslationZ: Double?
        var sampledMaskScale: SIMD2<Double>?
        var translationUnsupported = false
        var sampledOpacity: UInt8?
        /// The first source rectangle after supported literal sampling; nil means unresolved.
        public internal(set) var sampledFirstSourceArea: [Float]?

        enum CodingKeys: String, CodingKey {
            case time, type, offset, texture_numbers, source_areas, transform_fields, blend, sampling, type1_color_inputs, type11_color_inputs, dual_texture_raw_inputs
            case literal_opacity_input, opacity_mode_input, message_alpha_layer, source_area_mode_input, source_area_interpolation_flag
            case source_area_strength_input
            case anchor_ratio_inputs, position_mode_input, position_strength_input
            case time_control_inputs, child_time_endpoint, nested_motion_input, nested_literal_draw_state, nested_literal_draw_state_at_key
            case nested_color_curve, nested_mask_mode, type20_input, particle_raster_mode
        }
    }

    public func hasNoActiveDrawKey(_ container: ScriptLocation, selectedMember: Int32, time: Int32) -> Bool {
        // A known timeline emits nothing before its first key. Type 0 also emits no draw (0x587a32).
        motionKeys(container, selectedMember: selectedMember, time: time)?
            .allSatisfy { $0.type == 0 } == true
    }

    public func motionKeys(_ container: ScriptLocation, selectedMember: Int32, time: Int32) -> [MotionKey]? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              let layers = validTimelines[container.sourceSHA256]?[Int(selectedMember)] else { return nil }
        return sampleMotion(layers, container: container, selectedMember: selectedMember, time: Double(time))
    }

    package static let noiseMovieDigest = "1b82b450e94990e24eded3eab0c9719496515db59a27061483353d44d4f40c00"

    package func noiseMovieFrameIndex(_ container: ScriptLocation, time: Int32) throws -> Int {
        guard container.sourceSHA256 == Self.noiseMovieDigest,
              let keys = motionKeys(container, selectedMember: 0, time: time),
              let key = keys.first, key.type == 3, key.offset == 87, key.texture_numbers?.first == 1 else {
            throw ResourceError.rejected("imoavi_noise_motion_outside_profile")
        }
        // The key jumps back from 1060 to zero and linearly advances the source
        // position from 0 to 1000. The source computes position * count / 1000.
        let position = Int(1000 * Double(time % 1060) / 1060)
        return min(29, position * 30 / 1000)
    }

    package func noiseMovieFrame(_ container: ScriptLocation, data: Data, index: Int) throws -> Data {
        guard container.sourceSHA256 == Self.noiseMovieDigest,
              container.rangeSHA256 == container.sourceSHA256,
              container.byteOffset == 0, container.byteLength == data.count,
              ImageMemberRecipe.digest(data) == container.sourceSHA256,
              let member = texturesByContainer[container.sourceSHA256]?[1],
              member.format == "IMOAVI", let frames = member.imoavi_frame_references,
              frames.count == 30, frames.indices.contains(index) else {
            throw ResourceError.rejected("imoavi_noise_frame_outside_profile")
        }
        let payload = try member.payload(data)
        let frame = frames[index]
        guard frame.offset >= 0, frame.offset <= payload.count, frame.length > 0,
              frame.length <= payload.count - frame.offset else {
            throw ResourceError.rejected("imoavi_frame_range")
        }
        let jpeg = payload.subdata(in: frame.offset..<frame.offset + frame.length)
        guard ImageMemberRecipe.digest(jpeg) == frame.sha256 else {
            throw ResourceError.rejected("imoavi_frame_identity")
        }
        return jpeg
    }

    /// Sample a frozen candidate snapshot using the saved per-layer times.
    /// This does not advance the saved auxiliary state or establish original playback equivalence.
    package static let snowEyeDigest = "c3d9c39c47c53f289f3c2a9a0a9c5576adb731ee6f3d214140feed110cc2247a"

    // The action clock continues past 8000, while track 5 jumps back to 500.
    // Read the saved layer time once. The following type-0 key contributes
    // +34 to interpolation but never emits a texture (0x5acd69..0x5acea0).
    package func snowEyeVideo(_ source: ScriptLocation, member: Int32, times: [Int32],
                              bindings: [Int32: ScriptLocation]) throws
        -> (texture: ScriptLocation, ticks: Int32, offset: Int, layerTime: Float) {
        guard source.sourceSHA256 == Self.snowEyeDigest, member == 0,
              let tracks = validTimelines[source.sourceSHA256]?[Int(member)], tracks.count == 8,
              let keys = motionKeysAtSavedLayerTimesCandidate(source, selectedMember: member, layerTimes: times),
              keys.count == tracks.count, keys.filter({ $0.type != 0 }).count == 1,
              tracks[5].count == 4, tracks[5][1].time_control_inputs == [1, 0, 0, 0],
              keys[5].type == 4, keys[5].offset == 10238, keys[5].time == 500,
              keys[5].nested_literal_draw_state == true, keys[5].blend == 5, keys[5].sampling == 0,
              keys[5].sampledOpacity == 255, keys[5].source_areas == [[0,0,0,0], [0,0,0,0]],
              keys[5].literalAnchorRatio?.x == 0.5, keys[5].literalAnchorRatio?.y == 0.5,
              let fields = keys[5].transform_fields, fields["0x84"] == 960, fields["0x88"] == 540,
              fields["0x8c"] == 0, fields["0x90"] == 100, fields["0x94"] == 100, fields["0x98"] == 100,
              fields["0x9c"] == 0, fields["0xa0"] == 0, fields["0xa4"] == 0, fields["0xa8"] == 50,
              let mode = composedRasterModes(texture: keys[5], states: []), mode.blend == 7,
              let clock = keys[5].nested_motion_input, clock.mode == 1, clock.action == 0, clock.value == 0,
              tracks[5][1].type == 0, tracks[5][1].time == 8000,
              let end = tracks[5][1].child_time_endpoint, end == 8000,
              let slot = keys[5].texture_numbers?.first, bindings[slot] == nil,
              let entry = embeddedTexture(source, slot: slot), entry.hasZeroAnchorOffset,
              entry.location.rangeSHA256 == "e1bb7bf3dca4b7a09db02b591162a3a9a031b025ad21ecbaac2dc9acb1a631d7"
        else { throw ResourceError.rejected("snow_eye_track_or_texture_unverified") }
        let time = Float(bitPattern: UInt32(bitPattern: times[5]))
        // Mode 1: 0x5aac30 -> 0x4fcea8. Nonnegative Single truncates to ticks.
        let fraction = (time - Float(keys[5].time)) / Float(tracks[5][1].time - keys[5].time)
        guard (0..<1).contains(fraction) else { throw ResourceError.rejected("snow_eye_clock_range") }
        return (entry.location, Int32(Float(end) * fraction), keys[5].offset, time)
    }

    public func motionKeysAtSavedLayerTimesCandidate(_ container: ScriptLocation, selectedMember: Int32,
                                                      layerTimes: [Int32]) -> [MotionKey]? {
        let decodedTimes = layerTimes.map { Float(bitPattern: UInt32(bitPattern: $0)) }
        guard layerTimes.count == 256,
              decodedTimes.allSatisfy({ $0.isFinite && (0...16_777_216).contains($0) }),
              container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              let layers = validTimelines[container.sourceSHA256]?[Int(selectedMember)],
              layers.count <= layerTimes.count else { return nil }
        return sampleMotion(layers, container: container, selectedMember: selectedMember, time: 0,
                            savedLayerTimes: decodedTimes.map(Double.init))
    }

    /// Sample the shipped Snow window's per-layer clock snapshot only when the
    /// embedded draw and clock timelines match the audited literal-control profile.
    package func snowWindowFrameLiveLayerClockKeysCandidate(_ container: ScriptLocation,
                                                             selectedMember: Int32,
                                                             layerTimes: [Int32],
                                                             auxiliary: [Int32]) -> [MotionKey]? {
        let digest = "19eacc32755b0f71334e17fac78e5bcf261e022e6f6031a4042c85618686d463"
        let expectedTimes: [[Int32]] = [[0,250,1500,2500],[0,1500,2500,3500],[0,1500,2500,3500]]
        let expectedControls: [[[Int32]]] = [
            [[0,0,0,0],[0,0,0,0],[1,1,0,0],[0,0,0,0]],
            [[0,0,0,0],[1,0,0,0],[0,0,0,0],[0,0,0,0]],
            [[0,0,0,0],[1,0,0,0],[0,0,0,0],[0,0,0,0]],
        ]
        guard container.byteOffset == 0, container.sourceSHA256 == digest, container.rangeSHA256 == digest,
              selectedMember == 0, layerTimes.count == 256, auxiliary.count == 256,
              let clockTracks = validClockTimelines[digest]?[0], clockTracks.count == 3,
              let drawTracks = validTimelines[digest]?[0], drawTracks.count == 3,
              entriesByContainer[digest]?.first(where: { $0.motion_layer_flags != nil })?.motion_layer_flags?[0] == [1,1,1],
              embeddedTexture(container, slot: 0)?.name == "*MesAlpha.png",
              embeddedTexture(container, slot: 1)?.name == "*MesSurface.png",
              embeddedTexture(container, slot: 0)?.size == CGSize(width: 1920, height: 199),
              embeddedTexture(container, slot: 1)?.size == CGSize(width: 300, height: 50),
              messageAlphaTextureBindings(container).contains(where: {
                  $0.imageSlot == 0 && $0.name == "*MesAlpha.png" && $0.messageAlphaSlots == [0]
              }) else { return nil }
        for index in 0..<3 {
            guard clockTracks[index].map(\.time) == expectedTimes[index],
                  drawTracks[index].map(\.time) == expectedTimes[index],
                  clockTracks[index].compactMap(\.time_control_inputs) == expectedControls[index] else { return nil }
        }
        guard drawTracks[0].map(\.type) == [0,0,0,0],
              drawTracks[0].map(\.offset) == [386,846,1306,1766],
              drawTracks[1].map(\.type) == [4,0,0,0],
              drawTracks[1].map(\.offset) == [2264,2724,3184,3644],
              drawTracks[1][0].texture_numbers == [0],
              drawTracks[1].dropFirst().allSatisfy({ $0.texture_numbers == nil }),
              drawTracks[2].map(\.type) == [4,0,0,0],
              drawTracks[2].map(\.offset) == [4146,4606,5066,5526],
              drawTracks[2][0].texture_numbers == [1],
              drawTracks[2].dropFirst().allSatisfy({ $0.texture_numbers == nil }) else { return nil }
        func validClockWords(_ words: [Int32]) -> Bool {
            words.allSatisfy {
                let value = Float(bitPattern: UInt32(bitPattern: $0))
                return value.isFinite && (0...16_777_216).contains(value)
            }
        }
        guard validClockWords(layerTimes), validClockWords(auxiliary) else { return nil }
        return motionKeysAtSavedLayerTimesCandidate(container, selectedMember: selectedMember,
                                                     layerTimes: layerTimes)
    }

    /// Restricted research candidate for one integer clock increment. Only a single
    /// literal backward loop is modeled; terminal, scheduler, and original equivalence remain unsupported.
    public func advanceSavedLayerTimesCandidate(_ container: ScriptLocation, selectedMember: Int32,
                                                 layerTimes: [Int32], auxiliary: [Int32], delta: Int32)
        -> (times: [Int32], auxiliary: [Int32], keys: [MotionKey])? {
        let exactLimit: Int32 = 16_777_216
        guard (1...100_000).contains(delta), layerTimes.count == 256, auxiliary.count == 256,
              layerTimes.allSatisfy({ (0...exactLimit).contains($0) }),
              auxiliary.allSatisfy({ (0...exactLimit).contains($0) }),
              container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              let layers = validTimelines[container.sourceSHA256]?[Int(selectedMember)] else { return nil }
        var times = layerTimes, remaining = auxiliary
        for (index, layer) in layers.enumerated() {
            let current = times[index]
            guard let active = layer.lastIndex(where: { $0.time <= current }),
                  active + 1 < layer.count,
                  layer[active].time_control_inputs == [0, 0, 0, 0] else { return nil }
            let amount = max(0, delta - remaining[index])
            let next = Int64(current) + Int64(amount)
            guard next <= Int64(exactLimit), let last = layer.last,
                  next < Int64(last.time) else { return nil }
            let crossed = Array(layer[(active + 1)...].prefix(while: { Int64($0.time) <= next }))
            var destination = next
            if let control = crossed.last, control.time_control_inputs != [0, 0, 0, 0] {
                // Native control 1 with zero condition and alternate-variable inputs
                // uses the literal target index and carries excess time once.
                guard crossed.dropLast().allSatisfy({ $0.time_control_inputs == [0, 0, 0, 0] }),
                      let inputs = control.time_control_inputs, inputs.count == 4,
                      inputs[0] == 1, inputs[2] == 0, inputs[3] == 0,
                      layer.indices.contains(Int(inputs[1])) else { return nil }
                let target = layer[Int(inputs[1])]
                guard target.time < control.time, target.time_control_inputs == [0, 0, 0, 0] else { return nil }
                destination = Int64(target.time) + next - Int64(control.time)
                // Do not fold repeated loops or skip controls reached after the jump.
                guard destination < Int64(control.time),
                      layer.filter({ $0.time > target.time && Int64($0.time) <= destination })
                        .allSatisfy({ $0.time_control_inputs == [0, 0, 0, 0] }) else { return nil }
            } else {
                guard crossed.allSatisfy({ $0.time_control_inputs == [0, 0, 0, 0] }) else { return nil }
            }
            remaining[index] = max(0, remaining[index] - delta)
            times[index] = Int32(destination)
        }
        guard let keys = sampleMotion(layers, container: container, selectedMember: selectedMember,
                                      time: 0, savedLayerTimes: times.map(Double.init)) else { return nil }
        return (times, remaining, keys)
    }

    /// Time-zero type-6 region with identity host transform and no perspective
    /// or visibility suppression. This does not establish the active region.
    public func identityHostType6RegionCandidate(_ key: MotionKey, origin: SIMD2<Int32>) -> (x: [Float], y: [Float])? {
        guard key.type == 6, key.time == 0, !key.translationUnsupported,
              key.position_mode_input == 0, key.time_control_inputs == [0, 0, 0, 0],
              // 0x58d8a4 copies this key field to output +0xb2. The
              // 0x55b654 projection gate leaves mode zero unsuppressed;
              // an absent or different mode cannot establish that condition.
              key.dual_texture_raw_inputs?.output_b2 == 0,
              let anchor = key.literalAnchorRatio, anchor.x == 0, anchor.y == 0,
              let f = key.transform_fields, f["0x8c"] == 0, f["0x98"] == 100,
              f["0x9c"] == 0, f["0xa0"] == 0, f["0xa4"] == 0, f["0xa8"] == 0,
              let dx = f["0x84"], let dy = f["0x88"], let w = f["0x90"], let h = f["0x94"],
              (-8192...8192).contains(dx), (-8192...8192).contains(dy),
              (1...8192).contains(w), (1...8192).contains(h),
              (-32768...32767).contains(origin.x), (-32768...32767).contains(origin.y) else { return nil }
        // 0x58b512/0x58b55a store the scaled inputs as float; 0x584e08–0x584e24
        // multiplies by 100 before constructing the type-6 quad.
        let width = (Float(w) * Float(0.01)) * Float(100)
        let height = (Float(h) * Float(0.01)) * Float(100)
        let x0 = Float(origin.x) + Float(dx), y0 = Float(origin.y) + Float(dy)
        let x1 = x0 + width, y1 = y0 + height
        return (x: [x0, x1, x1, x0], y: [y0, y0, y1, y1])
    }

    /// Snow button_album.b type-6 region, using the decoded extended-scalar table
    /// for the dimension operands. This is an exact-resource CLI candidate; it
    /// does not establish original pointer dispatch or transform parity.
    public func snowAlbumType6RegionCandidate(_ key: MotionKey, container: ScriptLocation,
                                             origin: SIMD2<Int32>) -> (x: [Float], y: [Float])? {
        let auditedOffsets: Set<Int> = [2_342, 8_041, 17_492, 26_967, 36_434]
        let resourceSHA256 = "0849a2f859d15c67b9a11a8f787e2e7ecea5c55139ac20d2681fee8ef58f2116"
        guard container.byteOffset == 0, container.sourceSHA256 == resourceSHA256,
              container.rangeSHA256 == resourceSHA256,
              key.type == 6, key.time == 0, auditedOffsets.contains(key.offset),
              !key.translationUnsupported,
              let values = extendedValues(container),
              let widthValue = values[0], let heightValue = values[1],
              widthValue == 285, heightValue == 160,
              (1...8192).contains(widthValue), (1...8192).contains(heightValue),
              embeddedTexture(container, slot: 0)?.size == CGSize(width: 285, height: 190),
              (-32768...32767).contains(origin.x), (-32768...32767).contains(origin.y) else { return nil }
        // The fixed upstream re-decode maps type-6 transform fields 0x90/0x94
        // from the audited sentinels 0x10000000/0x10000001 to extended values
        // 0/1. The other five-key profile has dx=0, dy=15, z/rotation=0,
        // scale=100, and the region fits slot 0's 285x190 image.
        let width = Float(widthValue)
        let height = Float(heightValue)
        let x0 = Float(origin.x)
        let y0 = Float(origin.y) + 15
        let x1 = x0 + width
        let y1 = y0 + height
        return (x: [x0, x1, x1, x0], y: [y0, y0, y1, y1])
    }

    /// Preserve the original layer clock's fractional part for geometry sampling.
    public func motionKeysAtFractionalTime(_ container: ScriptLocation, selectedMember: Int32, time: Float) -> [MotionKey]? {
        guard time.isFinite, container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              let layers = validTimelines[container.sourceSHA256]?[Int(selectedMember)] else { return nil }
        return sampleMotion(layers, container: container, selectedMember: selectedMember, time: Double(time))
    }

    package func samplePartialMotion(_ container: ScriptLocation, selectedMember: Int32, time: Int32) -> [MotionKey]? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              let layers = entriesByContainer[container.sourceSHA256]?.first(where: {
                  $0.partial_motion_timelines != nil
              })?.partial_motion_timelines?[Int(selectedMember)],
              (1...256).contains(layers.count), layers.allSatisfy({ layer in
                  (1...255).contains(layer.count) && (layer.first?.time ?? -1) >= 0 &&
                        zip(layer, layer.dropFirst()).allSatisfy { $0.time < $1.time }
              }) else { return nil }
        return sampleMotion(layers, container: container, selectedMember: selectedMember, time: Double(time))
    }

    public func isNonDrawingMotion(_ container: ScriptLocation, selectedMember: Int32?) -> Bool {
        guard let selectedMember, selectedMember >= 0, container.byteOffset == 0,
              container.sourceSHA256 == container.rangeSHA256 else { return false }
        if let tracks = validTimelines[container.sourceSHA256]?[Int(selectedMember)] {
            // A temporary type-0 interval does not disable the whole action.
            return tracks.allSatisfy { $0.allSatisfy { $0.type == 0 } }
        }
        if let indices = entriesByContainer[container.sourceSHA256]?.first(where: {
            $0.non_drawing_motion_indices != nil
        })?.non_drawing_motion_indices {
            return indices.contains(selectedMember)
        }
        // Compatibility with older recipes. Both reviewed def actions have one
        // layer with four type-0 keys, skipped by the draw loop at 0x587a32.
        return selectedMember == 0 && [
            "1e24b54a80240c3a8727c9ea7185fb0ceb6f04fd1ef38aab8c9b0788d59a8c86",
            "bc57a36db245b73d43dd71bbb7ee41ca3fa79c2f68eefd70b121f51cd3399cdf"
        ].contains(container.sourceSHA256)
    }

    public func staticRasterPayload(_ data: Data, sourceFile: String, selectedMember: Int32?) throws -> Data {
        guard data.starts(with: Data("abmp12".utf8)) else { return data }
        let digest = ImageMemberRecipe.digest(data)
        let members = entriesByContainer[digest] ?? []
        // The audited text effect's def action holds one full-size opaque
        // raster at the host origin until its type-0 keys at tick 1000.
        if digest == "cd20f60e0984abd828a5f8c8567335a385339372dd99c2731def35ac4b4e972b",
           selectedMember == 0, let member = texturesByContainer[digest]?[0],
           member.motion_timelines?[0]?.map({ $0.first?.type }) == [16, 4, 17],
           member.format == "JPEG" {
            return try member.payload(data)
        }
        // The title host can display audited static members while animated
        // composition and cursor state transitions remain unavailable.
        let staticMember: String?
        switch sourceFile.lowercased().split(separator: "/").suffix(3).joined(separator: "/") {
        case "script/title/back01.b": staticMember = "bg01.jpg"
        case "script/title/back02.b": staticMember = "bg.png"
        case "script/title/cursor.b": staticMember = "cursor01.png"
        // The saved title frame's action 0 begins with a verified type-4 draw
        // from texture slot 0 at tick 0. Show that base image while the title
        // button's animated state and cursor transitions remain unsupported.
        case "script/title/button.b" where selectedMember == 0: staticMember = "Memory01.png"
        // The saved dialogue-window menu button uses action 0 for its named
        // inactive member. Other actions remain unsupported until their
        // serialized hover/help selection is mapped.
        case "avg/window/button_i.b" where selectedMember == 0: staticMember = "ウィンドウ消去_off.png"
        // The default *Enable action has one audited Frame.jpg texture at slot 0.
        // This supplies its static base frame; the complete motion is not modeled here.
        case "avg/window/animation.b" where selectedMember == 0: staticMember = "Frame.jpg"
        // The small auto control's observed default action is its first
        // named raster; non-default action selection remains unsupported.
        case "avg/window/button_s.b" where selectedMember == 0: staticMember = "Auto01.png"
        case "avg/uppermenu/button_s.b" where selectedMember == 0: staticMember = "ゲームの終了_off.png"
        // The pinned upper-menu frame has a single slot-0 raster member;
        // its default NoName action is a one-layer type-4 draw at zero anchor.
        case "avg/uppermenu/frame.b" where selectedMember == 0: staticMember = "メニューバー.png"
        case "script/saveload/button_l.b": staticMember = "戻る_off.png"
        case "script/saveload/button_data.b": staticMember = "セーブファイル_off.png"
        case "script/saveload/button_delete.b": staticMember = "削除ボタン_off.png"
        case "script/dialog/button_yes.b": staticMember = "確認_はい_off.png"
        case "script/dialog/button_no.b": staticMember = "確認_いいえ_off.png"
        // Action 0 of these audited log controls draws slot 0 with a 50% center anchor.
        case "script/log/button_jump.b" where selectedMember == 0 && digest == "338cadc3ac13bb4910489793357c54a1c5ad49a49c3ebb70097984b33e89869c":
            staticMember = "スキップ_off.png"
        case "script/log/button_l.b" where selectedMember == 0 && digest == "bf883fe2270eec13464517816f8c93b5606c457db1c08b97033a9ae5dc97e5d1":
            staticMember = "ゲームに戻る_off.png"
        case "script/log/button_voice.b" where selectedMember == 0 && digest == "b6d56d4bcac78361763b872a01d8b58fbc7b32e068545a6f7be03184ae918652":
            staticMember = "音声再生_off.png"
        default: staticMember = nil
        }
        if let staticMember {
            let bases = members.filter { $0.name == staticMember && ($0.format == "PNG" || $0.format == "JPEG") }
            if bases.count == 1, let base = bases.first { return try base.payload(data) }
        }
        // The game's Click motion uses a single audited raster payload,
        // duplicated across the container's two PNG entries.
        if sourceFile.lowercased().hasSuffix("/avg/window/click.b"),
           let selectedMember, selectedMember >= 0,
           let names = members.first(where: { $0.motion_name_candidates != nil })?.motion_name_candidates,
           Int(selectedMember) < names.count, names[Int(selectedMember)] == "Click",
           let first = members.first, first.format == "PNG",
           members.allSatisfy({ $0.format == "PNG" && $0.sha256 == first.sha256 }) {
            return try first.payload(data)
        }
        guard !members.isEmpty else {
            throw ResourceError.rejected("abmp_raster_recipe_missing")
        }
        guard !members.contains(where: { $0.motion_name_candidates != nil }) else {
            throw ResourceError.rejected("abmp_raster_requires_motion")
        }
        guard members.count == 1, let member = members.first else {
            throw ResourceError.rejected("abmp_raster_requires_composition")
        }
        guard ["PNG", "JPEG", "BMP", "DPNG", "ARGB"].contains(member.format ?? "") else {
            throw ResourceError.rejected("abmp_raster_member_format_unsupported")
        }
        return try member.payload(data)
    }

    public func choiceButtonPayload(_ data: Data, hovered: Bool) throws -> Data {
        let members = entriesByContainer[ImageMemberRecipe.digest(data)] ?? []
        let name = hovered ? "選択肢_on.png" : "選択肢_off.png"
        let matches = members.filter { $0.name == name && $0.format == "PNG" }
        guard matches.count == 1, let member = matches.first else {
            throw ResourceError.rejected("choice_button_raster_recipe_missing")
        }
        return try member.payload(data)
    }

    /// Displays an audited background bitmap while the ABMP composition is unresolved.
    public func interfaceBackgroundPreview(_ data: Data, sourceFile: String) throws -> Data? {
        let path = sourceFile.lowercased().split(separator: "/").suffix(3).joined(separator: "/")
        let backgroundName: String
        switch path {
        case "avg/window/windowframe_window.b", "avg/window/windowframe_window02.b":
            backgroundName = "*MesAlpha.png"
        case "avg/window/volumedisp.b":
            backgroundName = "VolumeBack.png"
        case "script/dialog/message.b":
            backgroundName = "確認_フレーム.png"
        default:
            return nil
        }
        guard data.starts(with: Data("abmp12".utf8)) else { return nil }
        let digest = ImageMemberRecipe.digest(data)
        let members = entriesByContainer[digest] ?? []
        guard members.count == 2, members.allSatisfy({ $0.format == "PNG" }),
              let background = members.first(where: { $0.name == backgroundName }),
              let surface = members.first(where: { $0.name == "*MesSurface.png" }) else { return nil }
        let backgroundSlot: Int?
        switch path {
        case "avg/window/windowframe_window.b", "avg/window/windowframe_window02.b": backgroundSlot = 0
        case "script/dialog/message.b": backgroundSlot = 1
        default: backgroundSlot = nil
        }
        if let backgroundSlot, members.contains(where: { $0.image_slot != nil }) {
            let slots = texturesByContainer[digest]
            guard let pinnedBackground = slots?[backgroundSlot], pinnedBackground.name == background.name,
                  slots?[1 - backgroundSlot]?.name == surface.name else {
                throw ResourceError.rejected("abmp_interface_texture_slot_mismatch")
            }
            return try pinnedBackground.payload(data)
        }
        return try background.payload(data)
    }

    public func dimensions(_ data: Data) throws -> (Int, Int, Int) {
        // The recipe is immutable. Byte identity scopes the successful result
        // to this recipe, without retaining decoded pixels or input bytes.
        let digest = ImageMemberRecipe.digest(data)
        let key = digest as NSString
        if let entry = dimensionsCache.entries.object(forKey: key) { return entry.dimensions }
        let dimensions = try decodeDimensions(data, digest: digest)
        dimensionsCache.entries.setObject(DimensionsCache.Entry(dimensions), forKey: key, cost: 128)
        return dimensions
    }

    private func decodeDimensions(_ data: Data, digest: String) throws -> (Int, Int, Int) {
        if data.starts(with: Data("abmp12".utf8)) {
            let members = entriesByContainer[digest] ?? []
            guard (1...128).contains(members.count) else {
                throw ResourceError.rejected(
                    "abmp_image_recipe_required:container_sha256=\(digest):recipe_container_count=\(entriesByContainer.count)")
            }
            if members.count == 1, let member = members.first, member.format == "MotionOnly" {
                let payload = try member.payload(data)
                guard payload.starts(with: Data([0x31, 0x50, 0x43, 0xff])),
                      let names = member.motion_name_candidates, !names.isEmpty else {
                    throw ResourceError.rejected("abmp_motion_recipe_required")
                }
                return (0,0,0)
            }
            var width = 0, height = 0, pixels = 0
            for member in members {
                let payload = try member.payload(data)
                let dimensions: (Int, Int)
                if member.format == "Ogg" {
                    dimensions = try ScriptMovieHeader.theoraDimensions(payload)
                    guard (1...8192).contains(dimensions.0), (1...8192).contains(dimensions.1) else {
                        throw ResourceError.rejected("theora_image_dimensions")
                    }
                } else if member.format == "IMOAVI" {
                    guard payload.starts(with: Data("IMOAVI".utf8)),
                          let width = member.width, let height = member.height,
                          (1...8192).contains(width), (1...8192).contains(height) else {
                        throw ResourceError.rejected("imoavi_image_recipe_required")
                    }
                    if let frames = member.imoavi_frame_references {
                        guard (1...255).contains(frames.count) else {
                            throw ResourceError.rejected("imoavi_frame_count")
                        }
                        var cursor = 0
                        for frame in frames {
                            guard frame.offset >= cursor, frame.offset <= payload.count,
                                  frame.length > 0, frame.length <= payload.count - frame.offset else {
                                throw ResourceError.rejected("imoavi_frame_range")
                            }
                            cursor = frame.offset + frame.length
                            let jpeg = payload.subdata(in: frame.offset..<cursor)
                            guard InventoryScanner.signature(jpeg) == "JPEG",
                                  ImageMemberRecipe.digest(jpeg) == frame.sha256 else {
                                throw ResourceError.rejected("imoavi_frame_identity")
                            }
                        }
                    }
                    dimensions = (width, height)
                } else {
                    let decoded = try ResourceImage.decode(payload)
                    dimensions = (decoded.image.width, decoded.image.height)
                }
                width = max(width, dimensions.0)
                height = max(height, dimensions.1)
                pixels += dimensions.0 * dimensions.1
                guard pixels <= 64*1024*1024 else { throw ResourceError.rejected("abmp_image_pixel_budget") }
            }
            return (width,height,members.count)
        }
        if data.starts(with: Data("OggS".utf8)) {
            let (width, height) = try ScriptMovieHeader.theoraDimensions(data)
            guard (1...8192).contains(width), (1...8192).contains(height) else {
                throw ResourceError.rejected("theora_image_dimensions")
            }
            return (width, height, 1)
        }
        let decoded = try ResourceImage.decode(data)
        return (decoded.image.width, decoded.image.height, 1)
    }

    public func memberLocation(_ container: ScriptLocation, named name: String) throws -> ScriptLocation? {
        guard let texture = try member(container, name) else { return nil }
        return ScriptLocation(sourceFile: container.sourceFile, sourceSHA256: container.sourceSHA256,
            byteOffset: texture.offset, byteLength: texture.length, rangeSHA256: texture.sha256, lineNumber: 1)
    }

    public func member(_ container: ScriptLocation, _ name: String) throws -> (offset: Int, length: Int, sha256: String)? {
        let matches = entriesByContainer[container.sourceSHA256]?.filter { $0.name == name } ?? []
        guard let member = matches.first else { return nil }
        // Separate image slots may carry byte-identical copies under one name.
        // Named binding uses the same payload in either slot.
        guard matches.allSatisfy({ candidate in
            candidate.sha256 == member.sha256 && candidate.format == member.format &&
                candidate.length == member.length && candidate.length > 0 &&
                candidate.offset >= 0 && candidate.offset <= container.byteLength &&
                candidate.length <= container.byteLength - candidate.offset
        }) else {
            throw ResourceError.rejected("ambiguous_or_invalid_image_member")
        }
        return (member.offset, member.length, member.sha256)
    }

    public func extendedValues(_ container: ScriptLocation) -> [Int: Int32]? {
        entriesByContainer[container.sourceSHA256]?.first { $0.extended_scalar_values != nil }?.extended_scalar_values
    }

    package func motionUpdateThreshold(_ container: ScriptLocation) -> Int32? {
        entriesByContainer[container.sourceSHA256]?.compactMap(\.motion_update_threshold).first?.effective_value
    }

    public func motionDurationInputs(_ container: ScriptLocation) -> (duration: Int32, loopStart: Int32)? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              let input = entriesByContainer[container.sourceSHA256]?.compactMap(\.motion_duration_inputs).first else {
            return nil
        }
        return (input.duration, input.loop_start)
    }

    public func motionCanvasInputs(_ container: ScriptLocation) -> (width: Int32, height: Int32)? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              let input = entriesByContainer[container.sourceSHA256]?.compactMap(\.motion_canvas_inputs).first,
              let width = Int32(exactly: input.width), let height = Int32(exactly: input.height) else { return nil }
        return (width, height)
    }

    public func motionNames(_ container: ScriptLocation) -> [String]? {
        entriesByContainer[container.sourceSHA256]?.first { $0.motion_name_candidates != nil }?.motion_name_candidates
    }

    public func motionLayerFlags(_ container: ScriptLocation, selectedMember: Int32) -> [UInt8]? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              let values = entriesByContainer[container.sourceSHA256]?.first(where: {
                  $0.motion_layer_flags != nil
              })?.motion_layer_flags?[Int(selectedMember)],
              values.count <= 256 else { return nil }
        return values
    }

    /// Restricted storage-clock candidate for the native per-layer time routine.
    /// Supports mode 0, literal mode 1, and a held mode 8 sound cue.
    public func advanceSavedLayerClockCandidate(_ container: ScriptLocation, selectedMember: Int32,
                                                 layerTimes: [Int32], auxiliary: [Int32], delta: Float)
        -> (times: [Int32], auxiliary: [Int32])? {
        let exactLimit: Float = 16_777_216
        guard delta.isFinite, (0...100_000).contains(delta), layerTimes.count == 256, auxiliary.count == 256,
              container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              let layers = validClockTimelines[container.sourceSHA256]?[Int(selectedMember)] else { return nil }
        var times = layerTimes.map { Float(bitPattern: UInt32(bitPattern: $0)) }
        var remaining = auxiliary.map { Float(bitPattern: UInt32(bitPattern: $0)) }
        for (index, layer) in layers.enumerated() {
            let current = times[index]
            let auxiliaryValue = remaining[index]
            guard current.isFinite, (0...exactLimit).contains(current),
                  auxiliaryValue.isFinite, (0...exactLimit).contains(auxiliaryValue),
                  let last = layer.last,
                  layer.allSatisfy({ $0.time_control_inputs?.count == 4 }) else { return nil }
            let endTime = Float(last.time)
            if current >= endTime {
                times[index] = endTime
                continue
            }
            var next = current
            if delta > 0 {
                if auxiliaryValue < delta {
                    let updated = Double(current) + (Double(delta) - Double(auxiliaryValue))
                    guard updated.isFinite, updated <= Double(exactLimit) else { return nil }
                    next = Float(updated)
                    remaining[index] = 0
                } else {
                    remaining[index] = auxiliaryValue - delta
                }
            }
            let active = layer.lastIndex(where: { Float($0.time) <= next }) ?? 0
            guard layer.indices.contains(active) else { return nil }
            let activeControl = layer[active].time_control_inputs ?? []
            // In Snow, control 7 at 0x218bfd calls the routine that sets
            // every layer to its final key. This verified action has one layer.
            if activeControl == [7, 0, 0, 0], layers.count == 1,
               container.sourceSHA256 == "5b6bcbd4be353a63bf17a9e5c728abb1dcc3f1a0c11b451b2dccaf7e6330bd55" ||
                (container.sourceSHA256 == "54f69308a047b67e4ab606516a14b60d5df89d0613503f8ecc594542d49bb664" &&
                 selectedMember == 0 && active == 1 && layer[active].time == 8000 && last.time == 10000) {
                times[index] = endTime
                continue
            }
            // Fifth-title 0x59ee58 calls the sound routine for mode 8 only
            // when the selected action or key changes. A held cue does not
            // alter either stored clock. This clock API does not dispatch cues.
            let heldSoundCue = activeControl.first == 8 &&
                active == (layer.lastIndex(where: { Float($0.time) <= current }) ?? 0)
            if activeControl == [0, 0, 0, 0] || heldSoundCue {
                let crossed = layer.enumerated().filter { $0.offset > active && Float($0.element.time) <= next }
                guard crossed.allSatisfy({ $0.element.time_control_inputs == [0, 0, 0, 0] }) else { return nil }
                times[index] = min(next, endTime)
                continue
            }
            // The native control-1 branch uses a literal target index when the
            // remaining control operands are zero, then carries excess time once.
            guard activeControl.count == 4, activeControl[0] == 1,
                  activeControl[2] == 0, activeControl[3] == 0,
                  layer.indices.contains(Int(activeControl[1])) else { return nil }
            let target = layer[Int(activeControl[1])]
            let controlTime = Float(layer[active].time)
            let targetTime = Float(target.time)
            // Snow 0x59f74d stores the target key time. At 0x59f765 a
            // self-target skips the excess-time addition at 0x59f774.
            if container.sourceSHA256 == "8b0e60d0c54a11e6c4f7da1d9d1c760b0e155a3846509f4f9875429434267cac",
               selectedMember == 0, index == 1, active == 0, activeControl == [1, 0, 0, 0],
               targetTime == 0, delta <= 50 {
                times[index] = targetTime
                continue
            }
            guard targetTime < controlTime,
                  layer[..<active].filter({ Float($0.time) > targetTime }).allSatisfy({
                      $0.time_control_inputs == [0, 0, 0, 0]
                  }) else { return nil }
            let destination = Double(targetTime) + (Double(next) - Double(controlTime))
            guard destination >= 0, destination < Double(controlTime),
                  destination <= Double(exactLimit),
                  layer.filter({ Float($0.time) > targetTime && Double($0.time) <= destination })
                      .allSatisfy({ $0.time_control_inputs == [0, 0, 0, 0] }) else { return nil }
            times[index] = Float(destination)
        }
        return (times.map { Int32(bitPattern: $0.bitPattern) },
                remaining.map { Int32(bitPattern: $0.bitPattern) })
    }
}
