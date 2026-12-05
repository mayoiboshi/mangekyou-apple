import Foundation
import CryptoKit
import CoreGraphics
import MangekyouCore

public struct ScriptImageRecipe: Decodable, Sendable {
    private let entriesByContainer: [String: [ImageMemberRecipe]]

    private let texturesByContainer: [String: [Int: ImageMemberRecipe]]
    private let validTimelines: [String: [Int: [[MotionKey]]]]
    private let validClockTimelines: [String: [Int: [[ImageLayerClockKey]]]]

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

    private static func isTinyAnchorOffsetCandidate(_ words: [UInt32]) -> Bool {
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
        public fileprivate(set) var sampledDualTransferValue: Int32?
        fileprivate let blend: Int32?
        fileprivate let sampling: UInt8?
        fileprivate let type1_color_inputs: [UInt32]?
        fileprivate let type11_color_inputs: [Int32]?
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
        let source_area_mode_input: UInt8?
        let source_area_interpolation_flag: Bool?
        let source_area_strength_input: Int32?
        let position_mode_input: UInt8?
        let position_strength_input: Int32?
        let time_control_inputs: [Int32]?
        fileprivate struct NestedMotionInput: Decodable, Sendable {
            let action: Int32
            let mode: UInt8
            let value: Int32

            var isLiteralTime: Bool { (0..<0x10000000).contains(value) }
        }
        fileprivate let nested_motion_input: NestedMotionInput?
        fileprivate let nested_literal_draw_state: Bool?
        fileprivate let nested_literal_draw_state_at_key: Bool?
        fileprivate var sampledNestedDrawStateIsLiteral = false
        fileprivate struct NestedColorCurve: Decodable, Sendable {
            let mode: UInt8
            let strength: Int32
            let additive: UInt32
            let multiplier: UInt32
            let transfer: Int32?
        }
        fileprivate let nested_color_curve: NestedColorCurve?
        fileprivate let nested_mask_mode: UInt32?
        fileprivate let type20_input: Type20Motion.Input?
        fileprivate var sampledType20Input: Type20Motion.Input?
        fileprivate let particle_raster_mode: Type20Motion.RasterMode?
        fileprivate var sampledParticlePose: Type20Motion.Pose?
        fileprivate var sampledNestedColors: (additive: UInt32, multiplier: UInt32)?
        fileprivate var sampledNestedMotionTick: Int32?
        fileprivate var sampledTranslation: (x: Double, y: Double)?
        fileprivate var sampledTranslationZ: Double?
        fileprivate var sampledMaskScale: SIMD2<Double>?
        fileprivate var translationUnsupported = false
        fileprivate var sampledOpacity: UInt8?
        /// The first source rectangle after supported literal sampling; nil means unresolved.
        public fileprivate(set) var sampledFirstSourceArea: [Float]?

        enum CodingKeys: String, CodingKey {
            case time, type, offset, texture_numbers, source_areas, transform_fields, blend, sampling, type1_color_inputs, type11_color_inputs, dual_texture_raw_inputs
            case literal_opacity_input, opacity_mode_input, source_area_mode_input, source_area_interpolation_flag
            case source_area_strength_input
            case anchor_ratio_inputs, position_mode_input, position_strength_input
            case time_control_inputs, nested_motion_input, nested_literal_draw_state, nested_literal_draw_state_at_key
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

    package struct DirectNestedMotionSample: Encodable {
        package struct OmittedKey: Encodable {
            package let type: Int32
            package let offset: Int
            package let reason: String
        }

        struct Type20Track: Encodable {
            struct Sample: Encodable {
                let instance: Type20Motion.Instance
                let wrappedClock: Int32
                let activeKeyOffsets: [Int]
                let projectedQuad: [[Float]]?
            }

            let trackOffset: Int
            let textureSlot: Int32
            let resource: ScriptLocation
            let randomTableSHA256: String
            let usedStartupFallback: Bool
            let samples: [Sample]
        }

        package let slot: Int32
        package let resource: ScriptLocation
        package let action: Int32
        package let ticks: Int32
        package let drawTypes: [Int32]
        var parentDrawKeyOffset: Int? = nil
        package fileprivate(set) var compositedDrawKeyOffsets: [Int] = []
        package fileprivate(set) var omittedDrawKeys: [OmittedKey] = []
        var children: [DirectNestedMotionSample]? = nil
        var type20Tracks: [Type20Track]? = nil

        package var unresolvedCount: Int {
            omittedDrawKeys.count + (children?.reduce(0) { $0 + $1.unresolvedCount } ?? 0)
        }

        package var unresolvedReasons: [String] {
            omittedDrawKeys.map { "\($0.offset):\($0.reason)" } +
                (children?.flatMap(\.unresolvedReasons) ?? [])
        }

        var hasCoverage: Bool {
            !compositedDrawKeyOffsets.isEmpty || children?.contains(where: \.hasCoverage) == true
        }
    }

    package struct DirectNestedMotionPreview {
        package let children: [DirectNestedMotionSample]
        package let isComplete: Bool
        package var hasCoverage: Bool { children.contains(where: \.hasCoverage) }
    }

    private struct DirectNestedDrawState {
        let origin: SIMD2<Int>
        var fractionalOrigin: SIMD2<Double> = .zero
        var usesTitleProjection = false
        let scale: SIMD2<Double>
        let depth: Int64
        let opacity: UInt8
        let sampling: UInt8
    }

    private struct DirectNestedSubmission {
        enum Draw {
            case texture(MotionKey, DirectNestedDrawState, Data)
            case particle(Int, Type20Motion.Raster)
            case titleFade(SIMD4<UInt8>)
        }
        let childIndex: Int
        let depth: Int64
        let draw: Draw
    }

    package func hasDirectNestedMotion(_ container: ScriptLocation) -> Bool {
        container.byteOffset == 0 && container.sourceSHA256 == container.rangeSHA256 &&
            entriesByContainer[container.sourceSHA256]?.contains { $0.direct_nested_motion_slots != nil } == true
    }

    package func hasAdditiveParticleOverlay(_ layer: ScriptMachine.StaticImageLayer) -> Bool {
        layer.selectedMember == 0 && hasDirectNestedMotion(layer.resource) && [
            "a5f0fb4e66b1f91d0c59d19e3117a7b174dd2a51fdcd690038425b544e38367b",
            "a7886869a6eb737a8aea908eaccb88250c3e281f9a5db6b4a6a0ddd44ae0d7e7"
        ].contains(layer.resource.rangeSHA256)
    }

    package static let screenParticleDigest = "03128957ebe27935b7189549f42e8300e4184c8bb72ee38b0bf948b5c80c3bbc"

    package final class TexturePixelsCache {
        private final class Entry: NSObject {
            let pixels: [[SIMD4<UInt8>]]
            init(_ pixels: [[SIMD4<UInt8>]]) { self.pixels = pixels }
        }

        private let entries = NSCache<NSString, Entry>()

        package init() {
            entries.totalCostLimit = 24 * 1024 * 1024
            entries.countLimit = 64
        }

        fileprivate func pixels(key: String, decode: () throws -> [[SIMD4<UInt8>]]) rethrows -> [[SIMD4<UInt8>]] {
            let key = key as NSString
            if let entry = entries.object(forKey: key) { return entry.pixels }
            let pixels = try decode()
            let cost = pixels.count * (pixels.first?.count ?? 0) * MemoryLayout<SIMD4<UInt8>>.stride
            if cost > 0, cost <= entries.totalCostLimit {
                entries.setObject(Entry(pixels), forKey: key, cost: cost)
            }
            return pixels
        }
    }

    /// The same audited nested-motion compositor used by the Mac player's title.
    /// Each playback host keeps its own cache.
    public final class FourthTitleRenderer {
        private let textures = TexturePixelsCache()

        public init() {}

        public func draw(_ layer: ScriptMachine.StaticImageLayer, data: Data,
                         recipe: ScriptImageRecipe, machine: ScriptMachine) throws -> CGImage? {
            guard layer.resource.sourceSHA256 == "e3ef4e84d81ebcb0b3d2c3e9773146d034111937c9f3a66d4a8fbe1533eaf4bc",
                  layer.selectedMember == 0, layer.x == 0, layer.y == 0,
                  layer.opacity == 255, layer.scaleXPercent == 100, layer.scaleYPercent == 100 else { return nil }
            return try recipe.particleOverlay(layer, data: data, screen: true,
                                              particleTable: machine.particleRandomTable, textureCache: textures) { preview in
                guard preview.isComplete else {
                    let reasons = preview.children.flatMap(\.unresolvedReasons)
                    throw ResourceError.rejected("particle_overlay_incomplete: " + reasons.joined(separator: ", "))
                }
            }
        }
    }

    package func particleOverlay(_ layer: ScriptMachine.StaticImageLayer, data: Data, screen: Bool,
                                  particleTable: () throws -> Data?,
                                  textureCache: TexturePixelsCache? = nil,
                                  onPreview: ((DirectNestedMotionPreview) throws -> Void)? = nil) throws -> CGImage? {
        let width = 1280, height = 720
        var pixels = Array(repeating: Array(repeating: SIMD4<UInt8>.zero, count: width), count: height)
        let preview = try drawDirectNestedMotionPreview(layer, data: data, particleTable: particleTable,
                                                        textureCache: textureCache, canvas: &pixels)
        if let onPreview {
            try onPreview(preview)
        } else {
            guard preview.isComplete else {
                throw ResourceError.rejected("particle_overlay_incomplete")
            }
        }
        guard preview.hasCoverage else { return nil }
        var bytes = Data(count: width * height * 4)
        bytes.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
            // The additive lanes are already weighted. Keep RGB intact
            // while storing a legal premultiplied Core Graphics sample.
            for y in pixels.indices {
                for x in pixels[y].indices {
                    let pixel = pixels[y][x]
                    let offset = (y * width + x) * 4
                    output[offset] = pixel.z
                    output[offset + 1] = pixel.y
                    output[offset + 2] = pixel.x
                    // Opaque black is neutral when the host uses screen blending.
                    output[offset + 3] = screen ? 255 : max(max(pixel.x, pixel.y), max(pixel.z, pixel.w))
                }
            }
        }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: [.byteOrder32Big, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)],
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent) else {
            throw ResourceError.rejected("particle_overlay_allocation")
        }
        return image
    }

    package func drawDirectNestedMotionPreview(_ layer: ScriptMachine.StaticImageLayer, data: Data,
                                               particleTable: () throws -> Data?,
                                               textureCache: TexturePixelsCache? = nil,
                                               canvas: inout [[SIMD4<UInt8>]]) throws -> DirectNestedMotionPreview {
        let container = layer.resource
        guard container.byteOffset == 0, container.byteLength == data.count,
              container.sourceSHA256 == container.rangeSHA256,
              ImageMemberRecipe.digest(data) == container.sourceSHA256,
              let selectedMember = layer.selectedMember, let time = layer.motionElapsedTicks,
              let profile = entriesByContainer[container.sourceSHA256]?.first(where: {
                  $0.direct_nested_motion_slots != nil
              }), let slots = profile.direct_nested_motion_slots,
              let parent = profile.partial_motion_timelines?[Int(selectedMember)],
              Self.hasSupportedLiteralClocks(parent),
              let keys = sampleMotion(parent, container: container, selectedMember: selectedMember,
                                      time: Double(time)) else {
            throw ResourceError.rejected("nested_motion_parent_unresolved")
        }
        let hostScale = SIMD2(Double(layer.scaleXPercent) / 100, Double(layer.scaleYPercent) / 100)
        let hostGeometrySupported = !layer.unappliedTransform && layer.fractionalScalePercent == nil &&
            layer.boundRasterPreview == nil && layer.boundTextureLocations.isEmpty && layer.filterOverrides.isEmpty &&
            (layer.textureFilter == nil || layer.textureFilter == 0) && hostScale.x > 0 && hostScale.y > 0
        let alignment = SIMD2(layer.alignmentXPercent, layer.alignmentYPercent)
        let unaligned = !layer.hasExplicitAlignment || alignment == .zero
        func requiresDraw(_ key: MotionKey) -> Bool {
            // 0x586b07 returns before particle evaluation when the sampled alpha is zero.
            key.type != 0 && (key.type != 20 || key.sampledOpacity != 0)
        }
        var nodes: [(parent: Int?, sample: DirectNestedMotionSample)] = []
        var submissions: [DirectNestedSubmission] = []
        var ordinaryCount = 0
        var allParentKeysResolved = true
        var randomTable: Result<Type20Motion.RandomTable, Error>?
        var particleCount = 0
        func submitParticles(_ key: MotionKey, slots: [Int: ImageMemberRecipe.DirectNestedMotion]?,
                             location: ScriptLocation, payload: Data, state: DirectNestedDrawState?,
                             index: Int) {
            do {
                guard let state, let input = key.sampledType20Input, let opacity = key.sampledOpacity,
                      let textureSlot = key.texture_numbers?.first, let sprite = slots?[Int(textureSlot)] else {
                    throw ResourceError.rejected("type20_emitter_input_unresolved")
                }
                let tableResult = randomTable ?? Result { try Type20Motion.RandomTable(particleTable()) }
                randomTable = tableResult
                let (track, draws, resolved) = try prepareType20Track(input, key: key, slot: textureSlot, sprite: sprite,
                    parentData: payload, parentLocation: location, table: tableResult.get(),
                    state: state, opacity: UInt8(Int(opacity) * Int(state.opacity) / 255),
                    childIndex: index, textureCache: textureCache)
                guard track.samples.count <= 1024 - particleCount else {
                    throw ResourceError.rejected("type20_instance_budget")
                }
                particleCount += track.samples.count
                nodes[index].sample.type20Tracks = (nodes[index].sample.type20Tracks ?? []) + [track]
                if !resolved {
                    nodes[index].sample.omittedDrawKeys.append(.init(type: key.type, offset: key.offset,
                        reason: "type20_instance_geometry_not_rendered"))
                }
                submissions.append(contentsOf: draws)
            } catch {
                nodes[index].sample.omittedDrawKeys.append(.init(type: key.type, offset: key.offset,
                    reason: String(describing: error)))
            }
        }
        func expand(_ key: MotionKey, slot: Int32, child: ImageMemberRecipe.DirectNestedMotion,
                    parent: Int?, location: ScriptLocation, payload: Data,
                    state: DirectNestedDrawState?, nesting: Int) throws {
            guard nesting <= 4, nodes.count < 64 else {
                throw ResourceError.rejected("nested_motion_draw_limit")
            }
            guard (0...255).contains(slot),
                  let action = key.nested_motion_input?.action, action >= 0,
                  let rawTick = key.sampledNestedMotionTick,
                  let layers = child.timelines[Int(action)], Self.hasSupportedLiteralClocks(layers) else {
                throw ResourceError.rejected("nested_motion_child_unresolved")
            }
            let childData = try child.boundPayload(payload, location: location)
            // Host playback candidate for the audited title scenery. Keep its
            // authored emitter curves and the two lamp phase offsets running
            // while the title composition remains on screen.
            let titleScenery = parent == nil && slot == 0 &&
                location.rangeSHA256 == "e3ef4e84d81ebcb0b3d2c3e9773146d034111937c9f3a66d4a8fbe1533eaf4bc" &&
                child.sha256 == "524b59b2d784bec22c21afe04135ddc24c318b0097c509189e6722015d09a3d1"
            let titleLamp = (slot == 1 || slot == 2) &&
                location.rangeSHA256 == "524b59b2d784bec22c21afe04135ddc24c318b0097c509189e6722015d09a3d1"
            let hostTick = titleScenery ? max(0, time) % 40_000 : max(0, time) % 2_000
            let titleFog = slot == 6 &&
                location.rangeSHA256 == "524b59b2d784bec22c21afe04135ddc24c318b0097c509189e6722015d09a3d1" &&
                child.sha256 == "451a92eacd3572c9882a1d61983504c39634af1415dd6e1f86cb825fc133c9c6"
            let ticks = try child.wrappedTick(titleScenery ? hostTick :
                titleLamp ? Int32(clamping: Int64(rawTick) + Int64(hostTick)) : titleFog ? 0 : rawTick)
            let samples = titleScenery ? layers.map { track in
                sampleMotion([track], container: container, selectedMember: action,
                             time: track.first?.type == 20 ? Double(ticks) : 0)
            } : [sampleMotion(layers, container: container, selectedMember: action, time: Double(ticks))]
            guard samples.allSatisfy({ $0 != nil }) else {
                throw ResourceError.rejected("nested_motion_child_clock_unresolved")
            }
            let active = samples.compactMap { $0 }.flatMap { $0 }
            let childLocation = ScriptLocation(sourceFile: location.sourceFile, sourceSHA256: location.sourceSHA256,
                byteOffset: location.byteOffset + child.offset, byteLength: child.length,
                rangeSHA256: child.sha256, lineNumber: 1)
            let activeKeys = active.filter(requiresDraw)
            let index = nodes.count
            nodes.append((parent, DirectNestedMotionSample(slot: slot, resource: childLocation, action: action,
                ticks: ticks, drawTypes: activeKeys.map(\.type), parentDrawKeyOffset: key.offset)))
            guard !activeKeys.isEmpty else { return }
            let titleProjection = parent == nil && slot == 0 && key.offset == 3989 &&
                location.rangeSHA256 == "e3ef4e84d81ebcb0b3d2c3e9773146d034111937c9f3a66d4a8fbe1533eaf4bc" &&
                key.position_mode_input == 3 && key.position_strength_input == 50 &&
                (key.sampledNestedDrawStateIsLiteral || key.sampledTranslationZ != nil)
            // The child inherits the parent's matrix and depth in the same
            // queue (0x5866aa/0x5866b9/0x586702), with inherited alpha and sampling
            // (0x587d3c–0x587d7b). The anchor uses the child's declared canvas.
            guard let state, let childCanvas = child.canvas,
               (0...8192).contains(childCanvas.width), (0...8192).contains(childCanvas.height),
               child.image_anchor_words == [0, 0, 0], key.sampledNestedDrawStateIsLiteral || titleProjection,
               key.blend == 0, let sampling = key.sampling, sampling == 0 || sampling == 2,
               let opacity = key.sampledOpacity,
               key.source_areas?.first == [0, 0, 0, 0], let anchor = key.literalAnchorRatio,
               let local = axisAlignedState([key], acceptingTitleDepth: titleProjection),
               local.scaleX > 0, local.scaleY > 0,
               let depth = key.transform_fields?["0xa8"] else {
                nodes[index].sample.omittedDrawKeys = activeKeys.map {
                    .init(type: $0.type, offset: $0.offset, reason: "nested_parent_draw_state_unsupported")
                }
                return
            }
            var worldOrigin = SIMD2(Double(state.origin.x), Double(state.origin.y)) + state.fractionalOrigin +
                state.scale * SIMD2(local.x - anchor.x * Double(childCanvas.width) * local.scaleX,
                                    local.y - anchor.y * Double(childCanvas.height) * local.scaleY)
            var perspective = 1.0
            if titleProjection {
                // 0x584baa negates authored Z before 0x581cdc subtracts it from 1000.
                let z = key.sampledTranslationZ ?? Double(key.transform_fields?["0x8c"] ?? 0)
                let center = SIMD2(Double(canvas.first?.count ?? 0), Double(canvas.count)) * 0.5
                perspective = 1000 / max(1000 + z, 10)
                worldOrigin = center + (worldOrigin - center) * perspective
            }
            let retainsFraction = titleProjection || state.usesTitleProjection
            guard let x = Int(exactly: retainsFraction ? worldOrigin.x.rounded(.down) : worldOrigin.x),
                  let y = Int(exactly: retainsFraction ? worldOrigin.y.rounded(.down) : worldOrigin.y) else {
                nodes[index].sample.omittedDrawKeys = activeKeys.map {
                    .init(type: $0.type, offset: $0.offset, reason: "nested_parent_origin_unsupported")
                }
                return
            }
            let childState = DirectNestedDrawState(origin: SIMD2(x, y),
                fractionalOrigin: worldOrigin - SIMD2(Double(x), Double(y)),
                usesTitleProjection: retainsFraction,
                scale: state.scale * SIMD2(local.scaleX, local.scaleY) * perspective, depth: state.depth + Int64(depth),
                opacity: UInt8(Int(opacity) * Int(state.opacity) / 255),
                sampling: state.sampling == 0 ? sampling : state.sampling)
            guard childState.opacity != 0 else { return }
            for leaf in activeKeys {
                if leaf.type == 20 {
                    submitParticles(leaf, slots: child.nested_slots, location: childLocation, payload: childData,
                                    state: childState, index: index)
                    continue
                }
                guard leaf.type == 4 || leaf.type == 10 && leaf.nested_mask_mode != nil,
                      let leafDepth = leaf.transform_fields?["0xa8"] else {
                    nodes[index].sample.omittedDrawKeys.append(.init(type: leaf.type, offset: leaf.offset,
                                                                     reason: "nested_draw_type_unsupported"))
                    continue
                }
                if leaf.type == 4, let leafSlot = leaf.texture_numbers?.first,
                   let nested = child.nested_slots?[Int(leafSlot)] {
                    do {
                        try expand(leaf, slot: leafSlot, child: nested, parent: index, location: childLocation,
                                   payload: childData, state: childState, nesting: nesting + 1)
                    } catch {
                        nodes[index].sample.omittedDrawKeys.append(.init(type: leaf.type, offset: leaf.offset,
                                                                         reason: String(describing: error)))
                    }
                    continue
                }
                guard leaf.sampledNestedDrawStateIsLiteral || leaf.sampledNestedColors != nil else {
                    nodes[index].sample.omittedDrawKeys.append(.init(type: leaf.type, offset: leaf.offset,
                                                                     reason: "nested_texture_draw_state_unsupported"))
                    continue
                }
                guard ordinaryCount < 64 else { throw ResourceError.rejected("nested_motion_draw_limit") }
                ordinaryCount += 1
                submissions.append(.init(childIndex: index, depth: childState.depth + Int64(leafDepth),
                                         draw: .texture(leaf, childState, childData)))
            }
        }
        let origin = SIMD2(Int(layer.x), Int(layer.y))
        func rootState(origin: SIMD2<Int>) -> DirectNestedDrawState {
            DirectNestedDrawState(origin: origin, scale: hostScale, depth: 0, opacity: layer.opacity, sampling: 0)
        }
        let rootDrawState: DirectNestedDrawState?
        if hostGeometrySupported, unaligned {
            rootDrawState = rootState(origin: origin)
        } else if hostGeometrySupported, let size = profile.motion_canvas_inputs,
                  (1...8192).contains(size.width), (1...8192).contains(size.height),
                  (0...100).contains(alignment.x), (0...100).contains(alignment.y),
                  let x = Int(exactly: Double(origin.x) - Double(size.width) * hostScale.x * Double(alignment.x) / 100),
                  let y = Int(exactly: Double(origin.y) - Double(size.height) * hostScale.y * Double(alignment.y) / 100) {
            rootDrawState = rootState(origin: SIMD2(x, y))
        } else {
            rootDrawState = nil
        }
        for key in keys where requiresDraw(key) {
            if container.rangeSHA256 == "e3ef4e84d81ebcb0b3d2c3e9773146d034111937c9f3a66d4a8fbe1533eaf4bc",
               key.type == 1, [403, 843].contains(key.offset),
               let rootDrawState, rootDrawState.origin == .zero, rootDrawState.scale == SIMD2(1, 1),
               let colors = key.sampledNestedColors, let alpha = key.sampledOpacity {
                if alpha == 0 { continue }
                let blue = UInt8(clamping: Int(colors.additive & 255) + Int(colors.multiplier & 255))
                let green = UInt8(clamping: Int(colors.additive >> 8 & 255) + Int(colors.multiplier >> 8 & 255))
                let red = UInt8(clamping: Int(colors.additive >> 16 & 255) + Int(colors.multiplier >> 16 & 255))
                let index = nodes.count
                nodes.append((nil, DirectNestedMotionSample(slot: -1, resource: container,
                    action: selectedMember, ticks: time, drawTypes: [key.type], parentDrawKeyOffset: key.offset)))
                submissions.append(.init(childIndex: index, depth: 20, draw: .titleFade(SIMD4(blue, green, red, alpha))))
                continue
            }
            if key.type == 20, let slot = key.texture_numbers?.first {
                guard nodes.count < 64 else { throw ResourceError.rejected("nested_motion_draw_limit") }
                let index = nodes.count
                nodes.append((nil, DirectNestedMotionSample(slot: slot, resource: container,
                    action: selectedMember, ticks: time, drawTypes: [key.type], parentDrawKeyOffset: key.offset)))
                if let rootDrawState {
                    submitParticles(key, slots: slots, location: container, payload: data,
                                    state: rootDrawState, index: index)
                } else {
                    let state = "transform=\(layer.unappliedTransform) fractional=\(layer.fractionalScalePercent != nil) " +
                        "alignment=\(layer.alignmentXPercent),\(layer.alignmentYPercent) " +
                        "filter=\(layer.textureFilter ?? 0) scale=\(layer.scaleXPercent),\(layer.scaleYPercent) " +
                        "overrides=\(layer.filterOverrides.count)"
                    nodes[index].sample.omittedDrawKeys.append(.init(type: key.type, offset: key.offset,
                        reason: "type20_host_geometry_unsupported: \(state)"))
                }
                continue
            }
            guard key.type == 4, let slot = key.texture_numbers?.first else {
                allParentKeysResolved = false
                continue
            }
            if let child = slots[Int(slot)] {
                try expand(key, slot: slot, child: child, parent: nil, location: container, payload: data,
                           state: hostGeometrySupported && unaligned && layer.opacity == 255 ? rootDrawState : nil,
                           nesting: 1)
                continue
            }
            guard let rootDrawState, key.sampledNestedDrawStateIsLiteral,
                  let depth = key.transform_fields?["0xa8"] else {
                allParentKeysResolved = false
                continue
            }
            guard nodes.count < 64, ordinaryCount < 64 else {
                throw ResourceError.rejected("nested_motion_draw_limit")
            }
            // A root raster and the expanded children share the same depth order.
            let index = nodes.count
            nodes.append((nil, DirectNestedMotionSample(slot: slot, resource: container, action: selectedMember,
                ticks: time, drawTypes: [key.type], parentDrawKeyOffset: key.offset)))
            ordinaryCount += 1
            submissions.append(.init(childIndex: index, depth: rootDrawState.depth + Int64(depth),
                                     draw: .texture(key, rootDrawState, data)))
        }
        let ordered = submissions.enumerated().sorted { ($0.element.depth, $0.offset) < ($1.element.depth, $1.offset) }
        for (_, submission) in ordered {
            let index = submission.childIndex
            switch submission.draw {
            case .titleFade(let color):
                let alpha = SIMD4<Int32>(repeating: Int32(color.w))
                let foreground = SIMD4<Int32>(Int32(color.x), Int32(color.y), Int32(color.z), 255) &* alpha
                for y in canvas.indices {
                    for x in canvas[y].indices {
                        let pixel = canvas[y][x]
                        let background = SIMD4<Int32>(truncatingIfNeeded: pixel) &* (SIMD4(repeating: 255) &- alpha)
                        canvas[y][x] = SIMD4<UInt8>(truncatingIfNeeded:
                            (foreground &+ background &+ SIMD4(repeating: 127)) / SIMD4(repeating: 255))
                    }
                }
                if let offset = nodes[index].sample.parentDrawKeyOffset {
                    nodes[index].sample.compositedDrawKeyOffsets.append(offset)
                }
            case .particle(let offset, let raster):
                if raster.draw(canvas: &canvas), !nodes[index].sample.compositedDrawKeyOffsets.contains(offset) {
                    nodes[index].sample.compositedDrawKeyOffsets.append(offset)
                }
            case .texture(let key, let state, let data):
                do {
                    let covered = key.type == 10
                        ? try drawDirectNestedMask(key, data: data, state: state, textureCache: textureCache, canvas: &canvas)
                        : try drawFullTexturePreview(key, container: data, origin: state.origin,
                            hostScale: state.scale, layerOpacity: state.opacity, inheritedSampling: state.sampling,
                            fractionalHostOrigin: state.fractionalOrigin,
                            projectedTitleRaster: state.usesTitleProjection,
                            textureCache: textureCache,
                            canvas: &canvas)
                    if covered { nodes[index].sample.compositedDrawKeyOffsets.append(key.offset) }
                } catch {
                    nodes[index].sample.omittedDrawKeys.append(.init(type: key.type, offset: key.offset,
                                                                     reason: String(describing: error)))
                }
            }
        }
        var children: [DirectNestedMotionSample] = []
        for index in nodes.indices.reversed() {
            var sample = nodes[index].sample
            sample.children?.reverse()
            if let parent = nodes[index].parent {
                if nodes[parent].sample.children == nil { nodes[parent].sample.children = [] }
                nodes[parent].sample.children?.append(sample)
            } else {
                children.append(sample)
            }
        }
        return DirectNestedMotionPreview(children: children.reversed(),
            isComplete: allParentKeysResolved && children.allSatisfy { $0.unresolvedCount == 0 })
    }

    private func prepareType20Track(_ input: Type20Motion.Input, key: MotionKey, slot: Int32,
                                    sprite: ImageMemberRecipe.DirectNestedMotion, parentData: Data,
                                    parentLocation: ScriptLocation, table: Type20Motion.RandomTable,
                                    state: DirectNestedDrawState, opacity: UInt8, childIndex: Int,
                                    textureCache: TexturePixelsCache?)
        throws -> (DirectNestedMotionSample.Type20Track, [DirectNestedSubmission], Bool) {
        guard let size = sprite.canvas,
              sprite.timelines.keys.sorted() == Array(0..<sprite.timelines.count),
              sprite.timelines.values.allSatisfy(Self.hasSupportedLiteralClocks) else {
            throw ResourceError.rejected("type20_sprite_actions_unresolved")
        }
        let spriteData = try sprite.boundPayload(parentData, location: parentLocation)
        let resource = ScriptLocation(sourceFile: parentLocation.sourceFile, sourceSHA256: parentLocation.sourceSHA256,
            byteOffset: parentLocation.byteOffset + sprite.offset, byteLength: sprite.length,
            rangeSHA256: sprite.sha256, lineNumber: 1)
        let instances = try Type20Motion.instances(input, table: table, actionCount: sprite.timelines.count,
            childSize: SIMD2(size.width, size.height), opacity: opacity)
        var textures: [Int: [[SIMD4<UInt8>]]] = [:]
        var draws: [DirectNestedSubmission] = []
        let hostOrigin = SIMD2(Float(Double(state.origin.x) + state.fractionalOrigin.x),
                               Float(Double(state.origin.y) + state.fractionalOrigin.y))
        let hostScale = SIMD2(Float(state.scale.x), Float(state.scale.y))
        let emitter = key.sampledParticlePose
        let blend: Type20Motion.Raster.Blend?
        switch key.blend {
        case nil, 0: blend = .normal
        case 2 where parentLocation.rangeSHA256 == Self.screenParticleDigest:
            blend = .screen
        case 7: blend = .additive
        default: blend = nil
        }
        let colors = key.sampledNestedColors
        guard key.nested_color_curve == nil || (colors?.additive == 0 && key.blend == 7) else {
            throw ResourceError.rejected("type20_emitter_color_unresolved")
        }
        let multiplierRGB = colors?.multiplier ?? 0xffffff
        let canProject = emitter != nil && blend != nil && state.sampling == 0 &&
            (key.sampling ?? 0) == 0 && sprite.image_anchor_words == [0, 0, 0]
        let samples = try instances.map { instance -> DirectNestedMotionSample.Type20Track.Sample in
            let time = try sprite.wrappedTick(instance.clock)
            guard let layers = sprite.timelines[Int(instance.action)],
                  let keys = sampleMotion(layers, container: resource, selectedMember: instance.action,
                                          time: Double(time)) else {
                throw ResourceError.rejected("type20_sprite_clock_unresolved")
            }
            let active = keys.filter { $0.type != 0 }
            let offsets = active.map(\.offset)
            guard canProject, let emitter, let blend, instance.opacity != 0, !active.isEmpty else {
                return .init(instance: instance, wrappedClock: time, activeKeyOffsets: offsets, projectedQuad: nil)
            }
            guard active.count == 1, let raster = active.first, raster.type == 4,
                  let pose = raster.sampledParticlePose, let alpha = raster.sampledOpacity,
                  let slot = raster.texture_numbers?.first,
                  let member = texturesByContainer[sprite.sha256]?[Int(slot)],
                  member.format == "PNG", member.image_anchor_words == [0, 0, 0] else {
                throw ResourceError.rejected("type20_sprite_raster_unresolved")
            }
            let pixels: [[SIMD4<UInt8>]]
            if let cached = textures[Int(slot)] {
                pixels = cached
            } else {
                func decode() throws -> [[SIMD4<UInt8>]] {
                    try ResourceImage.straightPNGPixels(member.payload(spriteData))
                }
                pixels = try textureCache?.pixels(key: "png:" + member.sha256, decode: decode) ?? decode()
                textures[Int(slot)] = pixels
            }
            guard let width = pixels.first?.count, (1...512).contains(width), (1...512).contains(pixels.count) else {
                throw ResourceError.rejected("type20_sprite_dimensions")
            }
            let w = Float(width), h = Float(pixels.count)
            let pivot = SIMD2(w, h) * pose.anchor
            let emitterPivot = SIMD2(input.volume[0], input.volume[1]) * emitter.anchor
            let points = [SIMD2<Float>.zero, SIMD2(w, 0), SIMD2(w, h), SIMD2(0, h)].map { point in
                // Sprite-local matrix, then per-instance scale and offset,
                // then the emitter rotation around its authored volume anchor.
                let local = pose.rotate((point - pivot) * pose.scale) + pose.translation
                let offset = SIMD2(instance.offset[0], instance.offset[1])
                let parent = emitter.project(local * instance.scale + offset - emitterPivot,
                    centeredZ: instance.offset[2] - input.volume[2] * 0.5) + emitter.translation
                return hostOrigin + parent * hostScale
            }
            guard points.allSatisfy({ (-32768...32767).contains($0.x) && (-32768...32767).contains($0.y) }) else {
                throw ResourceError.rejected("type20_projected_vertices_out_of_range")
            }
            // The raw depth mode is zero in this profile; 0x5823fc then
            // contributes zero, leaving the sum of the authored queue keys.
            let texture = Type20Motion.Raster(pixels: pixels, vertices: points,
                opacity: UInt8(Int(alpha) * Int(instance.opacity) / 255), blend: blend,
                multiplierRGB: multiplierRGB)
            draws.append(.init(childIndex: childIndex, depth: state.depth + emitter.depth + pose.depth,
                               draw: .particle(key.offset, texture)))
            return .init(instance: instance, wrappedClock: time, activeKeyOffsets: offsets,
                         projectedQuad: points.map { [$0.x, $0.y] })
        }
        return (.init(trackOffset: key.offset, textureSlot: slot, resource: resource, randomTableSHA256: table.sha256,
                      usedStartupFallback: table.usedStartupFallback, samples: samples), draws, canProject)
    }

    private static func hasSupportedLiteralClocks(_ layers: [[MotionKey]]) -> Bool {
        (1...256).contains(layers.count) && layers.allSatisfy { layer in
            guard (1...255).contains(layer.count), (layer.first?.time ?? -1) >= 0,
                  zip(layer, layer.dropFirst()).allSatisfy({ $0.time < $1.time }),
                  layer.allSatisfy({ $0.time_control_inputs?.count == 4 }) else { return false }
            let controls = layer.filter { $0.time_control_inputs?.first != 0 }
            guard let control = controls.first else { return true }
            guard controls.count == 1, let input = control.time_control_inputs,
                  input[0] == 1, input[2] == 0, input[3] == 0,
                  layer.indices.contains(Int(input[1])) else { return false }
            return layer[Int(input[1])].time < control.time
        }
    }

    private static func interpolationProgress(_ mode: UInt8, fraction: Float, strength: Int32?) -> Float? {
        switch mode {
        case 1: return fraction
        case 3, 4, 8:
            guard let strength, (0...255).contains(strength) else { return nil }
            let exponent = Float(1 + 1.4 * Double(strength) / 100)
            if mode == 8 {
                // 0x50bb9c applies the two power curves on either side of the midpoint.
                return fraction < 0.5 ? 0.5 * pow(fraction * 2, exponent)
                    : 1 - 0.5 * pow((1 - fraction) * 2, exponent)
            }
            return mode == 3 ? 1 - pow(1 - fraction, exponent) : pow(fraction, exponent)
        default: return nil
        }
    }

    private static func interpolatePackedColor(_ first: UInt32, _ second: UInt32, progress: Float) -> UInt32 {
        // 0x58ad0f rounds a byte weight; 0x4e09a0 divides each packed lane by 255.
        let weight = Int((progress * 255).rounded(.toNearestOrEven))
        var color: UInt32 = 0
        for shift in [0, 8, 16] {
            let a = Int((first >> shift) & 255), b = Int((second >> shift) & 255)
            color |= UInt32((a * (255 - weight) + b * weight) / 255) << shift
        }
        return color
    }

    private static let legacySaveMenuLoopDigests: Set<String> = [
        "95d1f278b398031e26ae93d5a7c40774979a79ce2012010e9708b99bc455c60d",
        "56364220b5ae5097dbbb9bf189e60db7c0beaa4d4295f37aa2b7259d62500782",
        "63334e09b3d483502b03de401134abc5f9c70f9e4fe1ab8e5936de2d6a6a9872",
        "6e3acebd1c0b2e1bb28c4c0d95c385de30fc7575bd464ebe46c34156ba96983b",
        "223df70710c923c12451f1e4a17681dd285147eb2e07c40d95ec26499005e62d",
    ]

    private func sampleMotion(_ layers: [[MotionKey]], container: ScriptLocation,
                              selectedMember: Int32, time: Double,
                              savedLayerTimes: [Double]? = nil) -> [MotionKey]? {
        guard time >= 0 else { return nil }
        return layers.enumerated().compactMap { entry -> MotionKey? in
            let (layerIndex, layer) = entry
            let time = savedLayerTimes.map { $0[layerIndex] } ?? time
            let sampleTime: Double
            if savedLayerTimes != nil {
                // Saved values already represent each layer's selected time;
                // applying the global-clock loop candidate again would change them.
                sampleTime = time
            } else if layer.allSatisfy({ $0.time_control_inputs?.count == 4 }),
               let control = layer.first(where: { ($0.time_control_inputs?.first ?? 0) != 0 }),
               let inputs = control.time_control_inputs,
               inputs[0] == 1, inputs[2] == 0, inputs[3] == 0,
               layer.indices.contains(Int(inputs[1])),
               case let start = layer[Int(inputs[1])].time, start < control.time {
                // Zero disables both variable lookups. The literal target is
                // +0xd4, and the jump carries excess time (0x57f7c7–0x57f8cf).
                let period = Double(control.time) - Double(start)
                sampleTime = time < Double(control.time) ? time : Double(start) + (time - Double(control.time)).truncatingRemainder(dividingBy: period)
            } else if Self.legacySaveMenuLoopDigests.contains(container.sourceSHA256),
                      layer.allSatisfy({ $0.time_control_inputs == nil }),
                      layer.first?.time == 0,
                      let jump = layer.firstIndex(where: { $0.time == 1000 && $0.type == 0 }),
                      (1...2).contains(jump), layer[jump - 1].time < 1000,
                      layer[..<jump].allSatisfy({ [4, 6, 11].contains($0.type) }) {
                // The audited legacy menu tracks jump to the preceding raster
                // or hit-region key, carrying excess time across the endpoint.
                let start = Double(layer[jump - 1].time)
                sampleTime = time < 1000 ? time : start + (time - 1000).truncatingRemainder(dividingBy: 1000 - start)
            } else if container.sourceSHA256 == "5b0f2bc31cc6b14311642df53590c1efd3edec3b6a032e13b90424ce70e99b03",
               selectedMember == 0, layer.first?.offset == 2133,
               layer.count == 4, layer[1].offset == 2573, layer[1].time == 1000 {
                // Older recipes omit the audited default action's control.
                sampleTime = time.truncatingRemainder(dividingBy: 1000)
            } else {
                sampleTime = time
            }
            // 0x58d685–0x58d698 clears only the current layer before its first key.
            var low = 0
            var high = layer.count
            while low < high {
                let middle = (low + high) / 2
                if Double(layer[middle].time) <= sampleTime {
                    low = middle + 1
                } else {
                    high = middle
                }
            }
            guard low > 0 else { return nil }
            let index = low - 1
            var key = layer[index]
            key.sampledNestedDrawStateIsLiteral = key.nested_literal_draw_state == true ||
                (sampleTime == Double(key.time) && key.nested_literal_draw_state_at_key == true)
            if let input = key.type20_input {
                let next = index < layer.count - 1 ? layer[index + 1] : nil
                let fraction = next.map { Float((sampleTime - Double(key.time)) / Double($0.time - key.time)) } ?? 0
                key.sampledType20Input = input.sampled(fraction: fraction, next: next?.type20_input)
            }
            if let mode = key.particle_raster_mode, mode.mode == 0 || mode.mode == 1,
               let fields = key.transform_fields, fields["0x8c"] == 0,
               let pitch = fields["0x9c"], let yaw = fields["0xa0"],
               mode.rotation_order == nil && pitch == 0 && yaw == 0 ||
                   mode.rotation_order == 0 && key.type == 20 && key.blend == 7 && mode.mode == 0 &&
                   (-360...360).contains(pitch) && (-360...360).contains(yaw),
               key.type == 20 || fields["0x98"] == 100,
               let anchor = key.literalAnchorRatio {
                let next = index < layer.count - 1 ? layer[index + 1] : nil
                let fraction = next.map { Float((sampleTime - Double(key.time)) / Double($0.time - key.time)) } ?? 0
                func field(_ name: String, flag: UInt8) -> Float? {
                    guard let start = fields[name], (-32768...32767).contains(start) else { return nil }
                    guard mode.mode == 1, mode.flags & flag != 0, fraction > 0 else { return Float(start) }
                    guard let end = next?.transform_fields?[name], (-32768...32767).contains(end),
                          next?.particle_raster_mode != nil else { return nil }
                    return Float(Double(start) * Double(1 - fraction) + Double(end) * Double(fraction))
                }
                if mode.mode == 0 || fraction == 0 || mode.flags & 1 == 0,
                   let x = field("0x84", flag: 2), let y = field("0x88", flag: 2),
                   let sx = field("0x90", flag: 4), let sy = field("0x94", flag: 4),
                   let angle = field("0xa4", flag: 8),
                   let depth = field("0xa8", flag: 32).flatMap(Int64.init(exactly:)),
                   sx > 0, sy > 0 {
                    key.sampledParticlePose = .init(translation: SIMD2(x, y),
                        scale: SIMD2(Float(Double(sx) * 0.01), Float(Double(sy) * 0.01)),
                        anchor: SIMD2(Float(anchor.x), Float(anchor.y)), angle: angle, depth: depth,
                        tilt: mode.rotation_order.map { _ in SIMD2(Float(pitch), Float(yaw)) })
                }
            }
            if let input = key.nested_motion_input, input.isLiteralTime {
                // 0x58bf24 uses mode 0 or linear mode 1 from 0x589ca0.
                // 0x404aa8 converts the sampled Float by truncating toward zero.
                if input.mode == 0 || input.mode == 1 && (index == layer.count - 1 || sampleTime == Double(key.time)) {
                    key.sampledNestedMotionTick = Int32(Float(input.value))
                } else if input.mode == 1, let next = layer[index + 1].nested_motion_input, next.isLiteralTime {
                    let duration = Int64(layer[index + 1].time) - Int64(key.time)
                    let fraction = Float((sampleTime - Double(key.time)) / Double(duration))
                    let value = Float(Double(Float(input.value)) * Double(1 - fraction) +
                                      Double(Float(next.value)) * Double(fraction))
                    key.sampledNestedMotionTick = Int32(value)
                }
            }
            if let input = key.dual_texture_raw_inputs, input.layout == "ablayer18",
               (0...255).contains(input.key_c8) {
                if sampleTime == Double(key.time) || key.opacity_mode_input == 0 || index == layer.count - 1 {
                    key.sampledDualTransferValue = input.key_c8
                } else if key.opacity_mode_input == 1,
                          let next = layer[index + 1].dual_texture_raw_inputs,
                          next.layout == input.layout, (0...255).contains(next.key_c8) {
                    let duration = Int64(layer[index + 1].time) - Int64(key.time)
                    let fraction = Float(sampleTime - Double(key.time)) / Float(duration)
                    let sampled = Float(input.key_c8) * (1 - fraction) + Float(next.key_c8) * fraction
                    key.sampledDualTransferValue = Int32(sampled.rounded(.toNearestOrEven))
                }
            }
            if sampleTime == Double(key.time) || key.opacity_mode_input == 0 || index == layer.count - 1 {
                key.sampledOpacity = key.literal_opacity_input
            } else if key.opacity_mode_input == 1, let start = key.literal_opacity_input,
                      let end = layer[index + 1].literal_opacity_input {
                let duration = Int64(layer[index + 1].time) - Int64(key.time)
                let fraction = Float(sampleTime - Double(key.time)) / Float(duration)
                // 0x50b9e4 followed by 0x50a840 with the default rounding mode.
                let opacity = Float(start) * (1 - fraction) + Float(end) * fraction
                key.sampledOpacity = UInt8(clamping: Int(opacity.rounded(.toNearestOrEven)))
            }
            if let color = key.nested_color_curve, color.additive <= 0xffffff, color.multiplier <= 0xffffff {
                if color.mode == 0 || (sampleTime == Double(key.time) && [1, 3, 4].contains(color.mode)) {
                    key.sampledNestedColors = (color.additive, color.multiplier)
                } else if index < layer.count - 1, let next = layer[index + 1].nested_color_curve,
                          next.additive <= 0xffffff, next.multiplier <= 0xffffff {
                    let duration = Int64(layer[index + 1].time) - Int64(key.time)
                    let fraction = Float((sampleTime - Double(key.time)) / Double(duration))
                    if let progress = Self.interpolationProgress(color.mode, fraction: fraction, strength: color.strength) {
                        key.sampledNestedColors = (
                            Self.interpolatePackedColor(color.additive, next.additive, progress: progress),
                            Self.interpolatePackedColor(color.multiplier, next.multiplier, progress: progress))
                    }
                }
                if key.sampledOpacity == nil, let mode = key.opacity_mode_input, index < layer.count - 1,
                   let start = key.literal_opacity_input, let end = layer[index + 1].literal_opacity_input {
                    let duration = Int64(layer[index + 1].time) - Int64(key.time)
                    let fraction = Float((sampleTime - Double(key.time)) / Double(duration))
                    if let progress = Self.interpolationProgress(mode, fraction: fraction, strength: color.strength) {
                        let alpha = Float(start) * (1 - progress) + Float(end) * progress
                        key.sampledOpacity = UInt8(clamping: Int(alpha.rounded(.toNearestOrEven)))
                    }
                }
                if key.nested_mask_mode != nil, let transfer = color.transfer, (0...255).contains(transfer),
                   let mode = key.opacity_mode_input {
                    // +0xc8 follows the same byte interpolation as opacity.
                    if mode == 0 || (sampleTime == Double(key.time) && [1, 3, 4].contains(mode)) {
                        key.sampledDualTransferValue = transfer
                    } else if index < layer.count - 1, let target = layer[index + 1].nested_color_curve?.transfer,
                              (0...255).contains(target) {
                        let duration = Int64(layer[index + 1].time) - Int64(key.time)
                        let fraction = Float((sampleTime - Double(key.time)) / Double(duration))
                        if let progress = Self.interpolationProgress(mode, fraction: fraction, strength: color.strength) {
                            let value = Float(transfer) * (1 - progress) + Float(target) * progress
                            key.sampledDualTransferValue = Int32(value.rounded(.toNearestOrEven))
                        }
                    }
                }
            }
            if sampleTime > Double(key.time), index < layer.count - 1, let mode = key.position_mode_input, mode != 0 {
                let next = layer[index + 1]
                let fraction = Float(sampleTime - Double(key.time)) / Float(Int64(next.time) - Int64(key.time))
                let progress = Self.interpolationProgress(mode, fraction: fraction, strength: key.position_strength_input)
                if let progress, let x0 = key.transform_fields?["0x84"], let y0 = key.transform_fields?["0x88"],
                   let x1 = next.transform_fields?["0x84"], let y1 = next.transform_fields?["0x88"],
                   [x0, y0, x1, y1].allSatisfy({ (-32768...32767).contains($0) }) {
                    key.sampledTranslation = (Double(Float(x0) * (1 - progress) + Float(x1) * progress),
                                              Double(Float(y0) * (1 - progress) + Float(y1) * progress))
                    if let z0 = key.transform_fields?["0x8c"], let z1 = next.transform_fields?["0x8c"],
                       (-32768...32767).contains(z0), (-32768...32767).contains(z1) {
                        key.sampledTranslationZ = Double(Float(z0) * (1 - progress) + Float(z1) * progress)
                    }
                    let titleMaskScale = key.type == 10 && mode == 8 && key.offset == 3510
                    let titleLampScale = key.type == 4 && (mode == 3 || mode == 4) &&
                        [843, 845, 1283, 1285].contains(key.offset) && key.nested_color_curve != nil
                    if titleMaskScale || titleLampScale,
                       let sx0 = key.transform_fields?["0x90"], let sy0 = key.transform_fields?["0x94"],
                       let sx1 = next.transform_fields?["0x90"], let sy1 = next.transform_fields?["0x94"],
                       [sx0, sy0, sx1, sy1].allSatisfy({ (50...100).contains($0) }) {
                        key.sampledMaskScale = SIMD2(Double(Float(sx0) * (1 - progress) + Float(sx1) * progress),
                                                     Double(Float(sy0) * (1 - progress) + Float(sy1) * progress))
                    }
                } else {
                    key.translationUnsupported = true
                }
            }
            if let mode = key.source_area_mode_input, let flag = key.source_area_interpolation_flag,
               let source = key.source_areas?.first, source.count == 4,
               source.allSatisfy({ (-32768...32767).contains($0) }) {
                // The special modes take a separate branch before the flag test (0x58ad97).
                if mode == 0 || (!flag && ![2, 5, 9, 10, 11].contains(mode)) {
                    key.sampledFirstSourceArea = source.map(Float.init)
                } else if mode == 1, flag {
                    let next = index + 1 < layer.count ? layer[index + 1] : key
                    if let target = next.source_areas?.first, target.count == 4,
                       target.allSatisfy({ (-32768...32767).contains($0) }) {
                        let fraction: Float = next.time == key.time ? 0 :
                            Float(sampleTime - Double(key.time)) / Float(Int64(next.time) - Int64(key.time))
                        key.sampledFirstSourceArea = zip(source, target).map {
                            Float($0) * (1 - fraction) + Float($1) * fraction
                        }
                    }
                }
            }
            return key
        }
    }

    /// Scope each supported texture command with the active type-16 keys.
    /// Type 17 removes the innermost scope, saturating at the base state.
    public func scopedTextureKeys(_ keys: [MotionKey]) -> [(texture: MotionKey, states: [MotionKey])]? {
        var states: [MotionKey] = []
        var textures: [(texture: MotionKey, states: [MotionKey])] = []
        for key in keys {
            switch key.type {
            case 0: continue
            case 4: textures.append((key, states))
            case 15: states.removeAll(keepingCapacity: true) // 0x586488 → backend command 13.
            case 16:
                // 0x55b8cb allocates 64 entries including the base state.
                // The overflow behavior is outside the preview profile.
                guard states.count < 63 else { return nil }
                states.append(key)
            case 17: _ = states.popLast()
            default: return nil
            }
        }
        return textures
    }

    public func composedRasterModes(texture: MotionKey, states: [MotionKey]) -> (blend: Int32, sampling: UInt8)? {
        guard let rawBlend = texture.blend, let rawSampling = texture.sampling else { return nil }
        func backendBlend(_ raw: Int32) -> Int32 {
            // 0x57e299 uses a lookup table rather than a linear numbering scheme.
            let modes: [Int32] = [1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 14, 12, 13, 15, 16]
            let code = Int(raw & 0x7f)
            return code < modes.count ? modes[code] : 3
        }
        func backendSampling(_ raw: UInt8) -> UInt8 { (1...4).contains(raw) ? raw : 0 }
        var blend = backendBlend(rawBlend)
        var sampling = backendSampling(rawSampling)
        for state in states {
            guard let rawBlend = state.blend, let rawSampling = state.sampling else { return nil }
            let stateBlend = backendBlend(rawBlend)
            let stateSampling = backendSampling(rawSampling)
            if stateBlend != 1 { blend = stateBlend }
            if stateSampling != 0 { sampling = stateSampling }
        }
        return (blend, sampling)
    }

    public func composedOpacity(texture: MotionKey, states: [MotionKey]) -> UInt8? {
        guard let alpha = texture.sampledOpacity else { return nil }
        var parent = 255
        for state in states {
            guard let opacity = state.sampledOpacity else { return nil }
            parent = parent * Int(opacity) / 255
        }
        return UInt8(Int(alpha) * parent / 255)
    }

    /// Axis-aligned state only. Keep references and nonzero angles outside this profile.
    public func axisAlignedState(_ states: [MotionKey]) -> (x: Double, y: Double, scaleX: Double, scaleY: Double)? {
        axisAlignedState(states, acceptingTitleDepth: false)
    }

    private func axisAlignedState(_ states: [MotionKey], acceptingTitleDepth: Bool)
        -> (x: Double, y: Double, scaleX: Double, scaleY: Double)? {
        var result = (x: 0.0, y: 0.0, scaleX: 1.0, scaleY: 1.0)
        for state in states {
            guard !state.translationUnsupported, let fields = state.transform_fields,
                  let z = fields["0x8c"], acceptingTitleDepth || (state.sampledTranslationZ ?? Double(z)) == 0,
                  fields["0x98"] == 100,
                  fields["0x9c"] == 0, fields["0xa0"] == 0,
                  fields["0xa4"] == 0, let order = fields["0xa8"],
                  // Type 4 submits this field with the host depth at 0x58573d–0x585749.
                  (order == 0 || state.type == 4),
                  let x = fields["0x84"], let y = fields["0x88"],
                  let scaleX = fields["0x90"], let scaleY = fields["0x94"],
                  [x, y, scaleX, scaleY].allSatisfy({ (-32768...32767).contains($0) }) else { return nil }
            result.x += state.sampledTranslation?.x ?? Double(x)
            result.y += state.sampledTranslation?.y ?? Double(y)
            result.scaleX *= (state.sampledMaskScale?.x ?? Double(scaleX)) / 100
            result.scaleY *= (state.sampledMaskScale?.y ?? Double(scaleY)) / 100
        }
        return result.scaleX.isFinite && result.scaleY.isFinite ? result : nil
    }

    /// Apply the backend's axis-aligned stack after the caller computes the host-space rectangle.
    public func applyingAxisAlignedState(_ states: [MotionKey], to rect: CGRect, target: CGSize) -> CGRect? {
        guard let state = axisAlignedState(states) else { return nil }
        let centerX = target.width / 2
        let centerY = target.height / 2
        let transform = CGAffineTransform(a: state.scaleX, b: 0, c: 0, d: state.scaleY,
            tx: centerX + (state.x - centerX) * state.scaleX,
            ty: centerY + (state.y - centerY) * state.scaleY)
        let result = rect.applying(transform)
        guard [result.minX, result.minY, result.width, result.height].allSatisfy(\.isFinite) else { return nil }
        return result
    }

    /// Geometry candidate for a literal, full-raster key with no additional texture offset.
    /// The caller supplies the host transform. Interpolated local geometry is separate.
    public func fullTextureRectangle(_ key: MotionKey, size: CGSize, host: CGAffineTransform) -> CGRect? {
        key.type == 4 ? fullTextureRectangle(key, size: size, host: host, anchorOverride: nil) : nil
    }

    private func fullTextureRectangle(_ key: MotionKey, size: CGSize, host: CGAffineTransform,
                                      anchorOverride: SIMD2<Double>?) -> CGRect? {
        let areaIsFull = key.source_area_mode_input == nil
            ? key.source_areas?.first == [0, 0, 0, 0]
            : key.sampledFirstSourceArea == [0, 0, 0, 0]
        guard areaIsFull,
              let anchor = key.literalAnchorRatio, let local = axisAlignedState([key]),
              local.scaleX > 0, local.scaleY > 0 else { return nil }
        // 0x584b75–0x584bc5 applies anchor translation, scale, then position.
        let width = size.width * local.scaleX
        let height = size.height * local.scaleY
        return CGRect(x: local.x - (anchorOverride?.x ?? anchor.x) * width,
                      y: local.y - (anchorOverride?.y ?? anchor.y) * height,
                      width: width, height: height).applying(host)
    }

    /// Geometry for an unscaled, unrotated type-11 key with two full textures.
    /// The caller supplies the sizes of the resolved images and the target origin.
    package func fullTwoTextureGeometry(_ key: MotionKey, first: CGSize, second: CGSize,
                                        origin: CGPoint) -> (target: CGRect, scanSelector: Int)? {
        guard key.type == 11, key.source_areas == [[0, 0, 0, 0], [0, 0, 0, 0]],
              let anchor = key.literalAnchorRatio, anchor.x == 0, anchor.y == 0,
              let local = axisAlignedState([key]), local.x == 0, local.y == 0,
              local.scaleX == 1, local.scaleY == 1,
              [first.width, first.height, second.width, second.height].allSatisfy({ (1...8192).contains($0) }),
              origin.x.isFinite, origin.y.isFinite else { return nil }
        // 0x584164 expands each zero rectangle using its own image handle.
        // 0x585ea9 uses the first rectangle's dimensions for the target.
        func quad(_ rect: CGRect) -> TwoTextureScanQuad {
            TwoTextureScanQuad(x: SIMD4(Float(rect.minX), Float(rect.maxX), Float(rect.maxX), Float(rect.minX)),
                               y: SIMD4(Float(rect.minY), Float(rect.minY), Float(rect.maxY), Float(rect.maxY)))
        }
        let target = CGRect(origin: origin, size: first)
        let selector = TwoTextureScanQuad.selector(target: quad(target),
            first: quad(CGRect(origin: .zero, size: first)), second: quad(CGRect(origin: .zero, size: second)))
        return (target, selector)
    }

    /// Default-blend preview for a literal, untranslated-in-Z type-4 raster key.
    /// Returns whether a nontransparent sample reached the canvas.
    /// Actual scanner selection and color preparation remain unverified.
    @discardableResult
    package func windowTextureIsOffCanvas(_ layer: ScriptMachine.StaticImageLayer, offsetY: CGFloat, canvasHeight: Int) -> Bool {
        guard layer.resource.sourceSHA256 == "49c040e37eebc295e9fc2b8fdf9db40e70cc773dd41ab9ae486e95dd84cdda39",
              layer.priority == 1500, layer.selectedMember == 0, layer.boundRasterPreview == nil,
              !layer.unappliedTransform, layer.alignmentXPercent == 0, layer.alignmentYPercent == 0,
              layer.scaleXPercent == 100, layer.scaleYPercent == 100,
              let time = layer.motionElapsedTicks, let keys = motionKeys(layer.resource, selectedMember: 0, time: time),
              keys.map(\.type) == [16, 4, 17],
              let texture = embeddedTexture(layer.resource, slot: 0), texture.hasZeroAnchorOffset,
              let size = texture.size, keys[1].texture_numbers == [0, 0],
              let rect = fullTextureRectangle(keys[1], size: size,
                  host: CGAffineTransform(translationX: CGFloat(layer.x), y: CGFloat(layer.y))) else { return false }
        // In this audited action the scope changes Y and alpha only.
        return rect.minY + offsetY >= CGFloat(canvasHeight)
    }

    package static func sampleDialogueWindow(closing: Bool, ticks: Int32) -> (y: CGFloat, alpha: UInt8) {
        // The audited *Enable and *Disable keys use modes 3 and 4, respectively.
        let fraction = Float(min(ticks, 250)) / 250
        let progress = closing ? fraction : 1 - fraction
        return (CGFloat(40 * pow(progress, 2.4)),
                UInt8(clamping: Int((255 * (1 - progress)).rounded(.toNearestOrEven))))
    }

    package func drawScopedTexturePreview(_ entries: [(texture: MotionKey, states: [MotionKey])],
                                          container: Data, boundTextures: [Int32: Data], origin: SIMD2<Int>,
                                          hostScale: SIMD2<Double>, anchorOverride: SIMD2<Double>?,
                                          layerOpacity: UInt8, sampling2CandidateSlot: Int32? = nil,
                                          allowTinyAnchorCandidate: Bool = false,
                                          projection: CGAffineTransform = .identity,
                                          projectionSampling: UInt8? = nil,
                                          canvas: inout [[SIMD4<UInt8>]]) throws -> Bool {
        guard (1...64).contains(entries.count) else {
            throw ResourceError.rejected("texture_preview_draw_limit")
        }
        // Unscoped textures share a host depth. For scoped commands the
        // ordering of state changes must be resolved together with draw order.
        let ordered = entries.allSatisfy { $0.states.isEmpty }
            ? entries.enumerated().sorted {
                ($0.element.texture.transform_fields?["0xa8"] ?? 0, $0.offset) <
                    ($1.element.texture.transform_fields?["0xa8"] ?? 0, $1.offset)
            }.map(\.element)
            : entries
        var staged = canvas
        var covered = false
        for entry in ordered {
            let drew = try drawFullTexturePreview(entry.texture, container: container,
                boundTextures: boundTextures, origin: origin, hostScale: hostScale,
                anchorOverride: anchorOverride, layerOpacity: layerOpacity, states: entry.states,
                sampling2CandidateSlot: sampling2CandidateSlot, allowTinyAnchorCandidate: allowTinyAnchorCandidate,
                projection: projection, projectionSampling: projectionSampling, canvas: &staged)
            covered = covered || drew
        }
        if covered { canvas = staged }
        return covered
    }

    package func drawFullTexturePreview(_ key: MotionKey, container data: Data,
                                        boundTextures: [Int32: Data] = [:],
                                        origin: SIMD2<Int>, hostScale: SIMD2<Double> = SIMD2(1, 1),
                                        anchorOverride: SIMD2<Double>? = nil,
                                        layerOpacity: UInt8 = 255,
                                        states: [MotionKey] = [],
                                        sampling2CandidateSlot: Int32? = nil,
                                        inheritedSampling: UInt8? = nil,
                                        allowTinyAnchorCandidate: Bool = false,
                                        fractionalHostOrigin: SIMD2<Double> = .zero,
                                        projectedTitleRaster: Bool = false,
                                        textureCache: TexturePixelsCache? = nil,
                                        projection: CGAffineTransform = .identity,
                                        projectionSampling: UInt8? = nil,
                                        canvas: inout [[SIMD4<UInt8>]]) throws -> Bool {
        guard key.type == 4 else { throw ResourceError.rejected("unsupported_texture_preview_key") }
        guard key.blend != nil, key.sampling != nil,
              states.allSatisfy({ $0.blend != nil && $0.sampling != nil }) else {
            throw ResourceError.rejected("texture_preview_recipe_missing_raster_modes")
        }
        guard let modes = composedRasterModes(texture: key, states: states),
              (modes.blend == 1 || modes.blend == 4) else {
            throw ResourceError.rejected("unsupported_texture_preview_raster_modes")
        }
        let sampling = projectionSampling ?? inheritedSampling.flatMap { $0 == 0 ? nil : $0 } ?? modes.sampling
        let projectedBilinear = projectionSampling == 2 && modes.blend == 1
        let sampling2Candidate = sampling == 2 && modes.blend == 1 &&
            sampling2CandidateSlot != nil && key.texture_numbers?.first == sampling2CandidateSlot &&
            sampling2CandidateSlot.flatMap { boundTextures[$0] } != nil
        let animatedLamp = key.type == 4 && key.nested_color_curve != nil &&
            [843, 845, 1283, 1285].contains(key.offset) &&
            (key.position_mode_input == 3 || key.position_mode_input == 4)
        let embeddedBilinear = sampling == 2 && modes.blend == 1 &&
            (key.sampledNestedDrawStateIsLiteral || animatedLamp) && states.isEmpty && boundTextures.isEmpty
        guard sampling == 0 || sampling2Candidate || embeddedBilinear || projectedBilinear else {
            throw ResourceError.rejected("unsupported_texture_preview_raster_modes")
        }
        guard let keyOpacity = composedOpacity(texture: key, states: states) else {
            throw ResourceError.rejected("unsupported_texture_preview_opacity")
        }
        guard modes.blend != 4 || (keyOpacity == 255 && layerOpacity == 255) else {
            throw ResourceError.rejected("screen_texture_preview_opacity_unsupported")
        }
        let payload: Data
        var textureDigest: String?
        var decodedRaster: ResourceImage?
        if let slot = key.texture_numbers?.first, let bound = boundTextures[slot] {
            payload = bound
            decodedRaster = try ResourceImage.decode(payload)
        } else {
            guard let slot = key.texture_numbers?.first,
                  let member = texturesByContainer[ImageMemberRecipe.digest(data)]?[Int(slot)],
                  member.image_anchor_words == [0, 0, 0] || (allowTinyAnchorCandidate &&
                    member.image_anchor_words.map(Self.isTinyAnchorOffsetCandidate) == true) else {
                throw ResourceError.rejected("unsupported_texture_preview_member_or_anchor")
            }
            payload = try member.payload(data)
            textureDigest = member.sha256
            // Keep the existing straight-PNG and opaque-JPEG sampling paths.
            let signature = InventoryScanner.signature(payload)
            decodedRaster = ["DPNG", "BMP", "ARGB"].contains(signature)
                ? try ResourceImage.decode(payload) : nil
        }
        guard
              let width = canvas.first?.count, canvas.allSatisfy({ $0.count == width }),
              (-32768...32767).contains(origin.x), (-32768...32767).contains(origin.y) else {
            throw ResourceError.rejected("unsupported_texture_preview_key")
        }
        let pixels: [[SIMD4<UInt8>]]
        let size: CGSize
        if let decodedRaster {
            pixels = []
            size = CGSize(width: decodedRaster.image.width, height: decodedRaster.image.height)
        } else if InventoryScanner.signature(payload) == "JPEG" {
            func decode() throws -> [[SIMD4<UInt8>]] {
                try ResourceImage.decode(payload).opaqueCanvas(over: CGColor(gray: 0, alpha: 1))
            }
            if let textureDigest, let textureCache {
                pixels = try textureCache.pixels(key: "jpeg:" + textureDigest, decode: decode)
            } else {
                pixels = try decode()
            }
            size = CGSize(width: pixels[0].count, height: pixels.count)
        } else {
            do {
                let straight: [[SIMD4<UInt8>]]
                if let textureDigest, let textureCache {
                    straight = try textureCache.pixels(key: "png:" + textureDigest) {
                        try ResourceImage.straightPNGPixels(payload)
                    }
                } else {
                    straight = try ResourceImage.straightPNGPixels(payload)
                }
                pixels = straight
                size = CGSize(width: straight[0].count, height: straight.count)
            } catch ResourceError.rejected("unsupported_straight_texture_layout") {
                // RGB and grayscale PNGs can decode successfully without exposing
                // the RGBA byte layout required by the straight-pixel scanner.
                let raster = try ResourceImage.decode(payload)
                decodedRaster = raster
                pixels = []
                size = CGSize(width: raster.image.width, height: raster.image.height)
            }
        }
        let area: [Float]?
        if key.source_area_mode_input == nil {
            // Older recipes did not preserve the rectangle mode. Only retain
            // their established all-zero full-texture profile.
            area = key.source_areas?.first == [0, 0, 0, 0] ? [0, 0, 0, 0] : nil
        } else {
            area = key.sampledFirstSourceArea
        }
        guard let area, area.count == 4, area.allSatisfy(\.isFinite) else {
            throw ResourceError.rejected("unsupported_texture_source_area")
        }
        let fullArea = area == [0, 0, 0, 0]
        guard !sampling2Candidate || (fullArea && decodedRaster != nil) else {
            throw ResourceError.rejected("sampling2_preview_requires_full_bound_texture")
        }
        if !fullArea, area.contains(where: { Int(exactly: $0) == nil }) {
            // The selected 0x5342c8 branch uses a direct scan when the
            // quantized source and target spans match. Keep this candidate
            // limited to unscaled, zero-origin source rectangles.
            guard projection.isIdentity, projectionSampling == nil, modes.blend == 4, states.isEmpty, decodedRaster == nil,
                  area[0] == 0, area[1] == 0, area[2] > 0, area[3] > 0,
                  area[2] <= Float(size.width), area[3] <= Float(size.height),
                  hostScale == SIMD2(1, 1), anchorOverride == nil,
                  let anchor = key.literalAnchorRatio, anchor.x == 0, anchor.y == 0,
                  let local = axisAlignedState([key]), local.scaleX == 1, local.scaleY == 1,
                  let left = Int(exactly: local.x), let top = Int(exactly: local.y),
                  (-65536...65536).contains(origin.x), (-65536...65536).contains(origin.y),
                  (-65536...65536).contains(left), (-65536...65536).contains(top),
                  let canvasWidth = canvas.first?.count, !canvas.isEmpty,
                  canvas.allSatisfy({ $0.count == canvasWidth }),
                  let x = Int32(exactly: origin.x + left), let y = Int32(exactly: origin.y + top),
                  x >= 0, y >= 0,
                  let targetWidth = SingleTextureScanBounds.quantized(area[2]),
                  let targetHeight = SingleTextureScanBounds.quantized(area[3]),
                  let sourceWidth = SingleTextureScanBounds.quantized(Float(area[2] / Float(size.width)) * Float(size.width)),
                  let sourceHeight = SingleTextureScanBounds.quantized(Float(area[3] / Float(size.height)) * Float(size.height)),
                  targetWidth == sourceWidth, targetHeight == sourceHeight,
                  let horizontal = SingleTextureScanBounds.inclusiveRange(start: Float(x), end: Float(x) + area[2], limit: canvasWidth),
                  let vertical = SingleTextureScanBounds.inclusiveRange(start: Float(y), end: Float(y) + area[3], limit: canvas.count),
                  horizontal.lowerBound >= Int(x), vertical.lowerBound >= Int(y),
                  horizontal.upperBound - Int(x) < Int(size.width),
                  vertical.upperBound - Int(y) < Int(size.height) else {
                throw ResourceError.rejected("unsupported_fractional_texture_geometry")
            }
            var covered = false
            for row in vertical {
                for column in horizontal {
                    let source = pixels[row - Int(y)][column - Int(x)]
                    guard source.w != 0 else { continue }
                    covered = true
                    canvas[row][column] = TwoTexturePixel.screenOntoTarget(source: source, target: canvas[row][column])
                }
            }
            return covered
        }
        let sourceArea = fullArea ? [0, 0, Int(size.width), Int(size.height)] : area.compactMap { Int(exactly: $0) }
        guard sourceArea.count == 4, sourceArea.allSatisfy({ $0 >= 0 }),
              sourceArea[0] <= Int(size.width), sourceArea[1] <= Int(size.height),
              sourceArea[2] <= Int(size.width) - sourceArea[0],
              sourceArea[3] <= Int(size.height) - sourceArea[1] else {
            throw ResourceError.rejected("unsupported_texture_source_area")
        }
        guard sourceArea[2] > 0, sourceArea[3] > 0 else { return false }
        guard (fullArea && modes.blend == 1) || decodedRaster == nil else {
            throw ResourceError.rejected("unsupported_texture_preview_pixel_format")
        }
        let host = CGAffineTransform(translationX: Double(origin.x) + fractionalHostOrigin.x,
                                     y: Double(origin.y) + fractionalHostOrigin.y)
            .scaledBy(x: hostScale.x, y: hostScale.y)
        let localRect: CGRect?
        if fullArea {
            localRect = fullTextureRectangle(key, size: size, host: host, anchorOverride: anchorOverride)
        } else if let anchor = key.literalAnchorRatio, let local = axisAlignedState([key]),
                  local.scaleX > 0, local.scaleY > 0 {
            let w = Double(sourceArea[2]) * local.scaleX, h = Double(sourceArea[3]) * local.scaleY
            localRect = CGRect(x: local.x - (anchorOverride?.x ?? anchor.x) * w,
                               y: local.y - (anchorOverride?.y ?? anchor.y) * h,
                               width: w, height: h).applying(host)
        } else { localRect = nil }
        guard let localRect,
              let unprojected = applyingAxisAlignedState(states, to: localRect,
                                                         target: CGSize(width: width, height: canvas.count)),
              hostScale.x != 0, hostScale.y != 0,
              let state = axisAlignedState(states), state.scaleX > 0, state.scaleY > 0 else {
            let local = axisAlignedState([key])
            let scoped = axisAlignedState(states)
            throw ResourceError.rejected("unsupported_texture_preview_geometry:local=\(local != nil):rect=\(localRect != nil):scoped=\(scoped != nil):texture=\(Int(size.width))x\(Int(size.height)):host_scale=\(hostScale.x),\(hostScale.y):anchor=\(key.literalAnchorRatio != nil)")
        }
        if projectedBilinear || projection.b != 0 || projection.c != 0 || projection.a < 0 || projection.d < 0 {
            guard fullArea, modes.blend == 1, inheritedSampling == nil else {
                throw ResourceError.rejected("camera_projected_texture_raster_unsupported")
            }
            let raster = try decodedRaster ?? ResourceImage.decode(payload)
            let opacity = UInt8((Int(keyOpacity) * Int(layerOpacity) + 127) / 255)
            return try raster.drawRasterPreview(bounds: unprojected, opacity: opacity,
                flipX: hostScale.x < 0, flipY: hostScale.y < 0, interpolation: sampling == 0 ? .none : .low,
                projection: projection, canvas: &canvas)
        }
        let rect = unprojected.applying(projection)
        guard let left = Int(exactly: rect.minX.rounded()), let top = Int(exactly: rect.minY.rounded()),
              let rasterWidth = Int(exactly: rect.width.rounded()), (1...65536).contains(rasterWidth),
              let rasterHeight = Int(exactly: rect.height.rounded()), (1...65536).contains(rasterHeight),
              (-65536...65536).contains(left), (-65536...65536).contains(top) else {
            throw ResourceError.rejected("unsupported_texture_preview_projected_bounds")
        }
        guard (fullArea && modes.blend == 1) ||
                          (hostScale.x == 1 && hostScale.y == 1 && state.scaleX == 1 && state.scaleY == 1 &&
                           rasterWidth == sourceArea[2] && rasterHeight == sourceArea[3]) else {
            throw ResourceError.rejected("scaled_texture_source_area_unsupported")
        }
        let inherited = inheritedSampling != nil
        // In the nested queue 0x587d45–0x587d56 truncates the inherited
        // opacity multiplication, before the scanner prepares its factor.
        let opacity = (Int(keyOpacity) * Int(layerOpacity) + (inherited ? 0 : 127)) / 255
        guard opacity > 0 else { return false }
        let opacityScale = UInt8((opacity >> 1) + (opacity >> 7))
        if inherited, let colors = key.sampledNestedColors,
           colors.additive != 0 || colors.multiplier != 0xffffff {
            guard fullArea, decodedRaster == nil, sampling == 0, modes.blend == 1,
                  hostScale.x > 0, hostScale.y > 0, rect.size == size,
                  rect.minX >= 0, rect.minY >= 0,
                  Int(exactly: rect.minX * 2) != nil, Int(exactly: rect.minY * 2) != nil else {
                throw ResourceError.rejected("nested_color_raster_geometry_unsupported")
            }
            let tint = TwoTexturePixel.scannerColors(additiveRGB: colors.additive, multiplierRGB: colors.multiplier,
                                                    multiplierAlpha: UInt8(opacity))
            guard let columns = SingleTextureScanBounds.inclusiveRange(start: Float(rect.minX), end: Float(rect.maxX),
                    limit: width),
                  let rows = SingleTextureScanBounds.inclusiveRange(start: Float(rect.minY), end: Float(rect.maxY),
                    limit: canvas.count) else { return false }
            // At the integer trailing edge the direct scan reads the replicated texel.
            var covered = false
            for y in rows {
                let row = pixels[min(y - rows.lowerBound, pixels.count - 1)]
                for x in columns {
                    let pixel = row[min(x - columns.lowerBound, row.count - 1)]
                    guard (Int(pixel.w) * Int(tint.multiplier.w)) >> 7 != 0 else { continue }
                    canvas[y][x] = TwoTexturePixel.blendOntoTarget(
                        source: SIMD4<Int16>(truncatingIfNeeded: pixel), target: canvas[y][x],
                        multiplier: tint.multiplier, additive: tint.additive)
                    covered = true
                }
            }
            return covered
        }
        if embeddedBilinear {
            guard fullArea, decodedRaster == nil, hostScale.x > 0, hostScale.y > 0,
                  projectedTitleRaster || animatedLamp ||
                    (rect.minX >= 0 && rect.minY >= 0 && rect.size == size &&
                     Int(exactly: rect.minX * 2) != nil && Int(exactly: rect.minY * 2) != nil) else {
                throw ResourceError.rejected("embedded_bilinear_geometry_unsupported")
            }
            return Self.drawBilinearRaster(pixels, bounds: rect, opacityScale: opacityScale,
                                           clippingNegativeStart: projectedTitleRaster || animatedLamp, canvas: &canvas)
        }
        let xStart = max(0, -left)
        let yStart = max(0, -top)
        let xEnd = min(rasterWidth, width - left)
        let yEnd = min(rasterHeight, canvas.count - top)
        guard xStart < xEnd, yStart < yEnd else { return false }
        if let decodedRaster {
            return try decodedRaster.drawRasterPreview(origin: SIMD2(left, top), opacity: UInt8(opacity),
                size: SIMD2(rasterWidth, rasterHeight), flipX: hostScale.x < 0, flipY: hostScale.y < 0,
                interpolation: sampling2Candidate ? .low : .none,
                canvas: &canvas)
        }
        var coveredPixels = false
        for y in yStart..<yEnd {
            let sampleY = hostScale.y < 0 ? rasterHeight - 1 - y : y
            let row = pixels[sourceArea[1] + sampleY * sourceArea[3] / rasterHeight]
            for x in xStart..<xEnd {
                let sampleX = hostScale.x < 0 ? rasterWidth - 1 - x : x
                let source = row[sourceArea[0] + sampleX * sourceArea[2] / rasterWidth]
                let alpha = inherited ? (Int(source.w) * Int(opacityScale)) >> 7 :
                    (Int(source.w) * opacity + 127) / 255
                guard alpha != 0 else { continue }
                coveredPixels = true
                if modes.blend == 4 {
                    canvas[top + y][left + x] = TwoTexturePixel.screenOntoTarget(
                        source: source, target: canvas[top + y][left + x])
                } else {
                    canvas[top + y][left + x] = TwoTexturePixel.blendOntoTarget(
                        source: SIMD4(Int16(source.x), Int16(source.y), Int16(source.z), Int16(alpha)),
                        target: canvas[top + y][left + x])
                }
            }
        }
        return coveredPixels
    }

    private static func drawBilinearRaster(_ pixels: [[SIMD4<UInt8>]], bounds: CGRect,
                                               opacityScale: UInt8,
                                               clippingNegativeStart: Bool,
                                               canvas: inout [[SIMD4<UInt8>]]) -> Bool {
        guard let sourceWidth = pixels.first?.count, let targetWidth = canvas.first?.count,
              let columns = SingleTextureScanBounds.coordinateSpan(start: Float(bounds.minX), end: Float(bounds.maxX),
                sourceStart: 0, sourceEnd: Float(sourceWidth), limit: targetWidth,
                clippingNegativeStart: clippingNegativeStart),
              let rows = SingleTextureScanBounds.coordinateSpan(start: Float(bounds.minY), end: Float(bounds.maxY),
                sourceStart: 0, sourceEnd: Float(pixels.count), limit: canvas.count,
                clippingNegativeStart: clippingNegativeStart) else { return false }
        // 0x536df8 subtracts half a texel and uses the top seven fractional
        // bits. Texels outside the image come from its replicated padding.
        func indices(_ position: Int, length: Int) -> (Int, Int, Int16) {
            let shifted = position - 32768
            let left = shifted >> 16
            return (max(0, min(left, length - 1)), max(0, min(left + 1, length - 1)),
                    Int16((shifted & 65535) >> 9))
        }
        func interpolate(_ a: SIMD4<Int16>, _ b: SIMD4<Int16>, weight: Int16) -> SIMD4<Int16> {
            a &+ (((b &- a) &* weight) &>> 7)
        }
        let xSamples = columns.pixels.enumerated().map { i, _ in
            indices(Int(columns.firstFixed) + i * Int(columns.stepFixed), length: sourceWidth)
        }
        var covered = false
        for (i, y) in rows.pixels.enumerated() {
            let (a, b, wy) = indices(Int(rows.firstFixed) + i * Int(rows.stepFixed), length: pixels.count)
            let upper = pixels[a]
            let lower = pixels[b]
            for (x, sample) in zip(columns.pixels, xSamples) {
                let (a, b, wx) = sample
                let north = interpolate(SIMD4<Int16>(truncatingIfNeeded: upper[a]),
                                        SIMD4<Int16>(truncatingIfNeeded: upper[b]), weight: wx)
                let south = interpolate(SIMD4<Int16>(truncatingIfNeeded: lower[a]),
                                        SIMD4<Int16>(truncatingIfNeeded: lower[b]), weight: wx)
                var source = interpolate(north, south, weight: wy)
                source.w = (source.w * Int16(opacityScale)) >> 7
                guard source.w != 0 else { continue }
                covered = true
                if source.w == 255 {
                    // Default blend at alpha 255 reduces to an exact source copy.
                    canvas[y][x] = SIMD4<UInt8>(truncatingIfNeeded: source)
                } else {
                    canvas[y][x] = TwoTexturePixel.blendOntoTarget(source: source, target: canvas[y][x])
                }
            }
        }
        return covered
    }

    private func drawDirectNestedMask(_ key: MotionKey, data: Data, state: DirectNestedDrawState,
                                      textureCache: TexturePixelsCache?,
                                      canvas: inout [[SIMD4<UInt8>]]) throws -> Bool {
        guard key.blend == 0, key.sampling == 0, state.sampling == 0, state.scale == SIMD2(1, 1),
              key.source_areas == [[0, 0, 0, 0], [0, 0, 0, 0]],
              let colors = key.sampledNestedColors, let opacity = key.sampledOpacity,
              let mode = key.nested_mask_mode, mode <= 7, let transfer = key.sampledDualTransferValue,
              let prepared = TwoTexturePixel.command3Threshold(value: transfer, rawMode: mode),
              let numbers = key.texture_numbers, numbers.count == 2, numbers[0] != numbers[1],
              let members = texturesByContainer[ImageMemberRecipe.digest(data)],
              let first = members[Int(numbers[0])], let second = members[Int(numbers[1])],
              first.image_anchor_words == [0, 0, 0], second.image_anchor_words == [0, 0, 0],
              first.format == "PNG", second.format == "PNG",
              let width = canvas.first?.count else {
            throw ResourceError.rejected("nested_mask_inputs_unsupported")
        }
        let sourcePayload = try first.payload(data)
        let source = try textureCache?.pixels(key: "png:" + first.sha256) {
            try ResourceImage.straightPNGPixels(sourcePayload)
        } ?? ResourceImage.straightPNGPixels(sourcePayload)
        let maskData = try second.payload(data)
        func decodeMask() throws -> [[SIMD4<UInt8>]] {
            do {
                return try ResourceImage.straightPNGPixels(maskData)
            } catch ResourceError.rejected("unsupported_straight_texture_layout") {
                let raster = try ResourceImage.decode(maskData)
                guard raster.image.alphaInfo == .none || raster.image.alphaInfo == .noneSkipLast ||
                      raster.image.alphaInfo == .noneSkipFirst else {
                    throw ResourceError.rejected("nested_mask_layout_unsupported")
                }
                return try raster.opaqueCanvas(over: CGColor(gray: 0, alpha: 1))
            }
        }
        let mask = try textureCache?.pixels(key: "mask:" + second.sha256, decode: decodeMask) ?? decodeMask()
        guard let sourceWidth = source.first?.count, let maskWidth = mask.first?.count,
              sourceWidth > 0, maskWidth > 0, !source.isEmpty, !mask.isEmpty,
              sourceWidth != maskWidth || source.count != mask.count else {
            throw ResourceError.rejected("nested_mask_scan_profile_unsupported")
        }
        let size = CGSize(width: sourceWidth, height: source.count)
        let host = CGAffineTransform(translationX: CGFloat(state.origin.x), y: CGFloat(state.origin.y))
        let titleMaskScale = ImageMemberRecipe.digest(data) ==
            "81989a64c16842b1924f17b05bacc467d8db6462373fc58ae41d5f5de2a911c8" &&
            key.offset == 3510 && key.position_mode_input == 8
        guard let bounds = fullTextureRectangle(key, size: size, host: host, anchorOverride: nil),
              bounds.size == size || titleMaskScale,
              bounds.minX >= 0, bounds.minY >= 0,
              titleMaskScale || (Int(exactly: bounds.minX * 2) != nil && Int(exactly: bounds.minY * 2) != nil) else {
            throw ResourceError.rejected("nested_mask_geometry_unsupported")
        }
        guard let columns = SingleTextureScanBounds.coordinateSpan(start: Float(bounds.minX), end: Float(bounds.maxX),
                sourceStart: 0, sourceEnd: Float(sourceWidth), limit: width),
              let maskColumns = SingleTextureScanBounds.coordinateSpan(start: Float(bounds.minX), end: Float(bounds.maxX),
                sourceStart: 0, sourceEnd: Float(maskWidth), limit: width),
              let rows = SingleTextureScanBounds.inclusiveRange(start: Float(bounds.minY), end: Float(bounds.maxY),
                limit: canvas.count) else { return false }
        let drawOpacity = UInt8(Int(opacity) * Int(state.opacity) / 255)
        let tint = TwoTexturePixel.scannerColors(additiveRGB: colors.additive, multiplierRGB: colors.multiplier,
                                                 multiplierAlpha: drawOpacity)
        // 0x53a870 advances Y in the edge table as Float; 0x53ac94
        // converts each row's values, and the per-pixel X steps, to 16.16.
        let topOffset = Float(rows.lowerBound) - Float(bounds.minY)
        let sourceStepY = Float(source.count) / Float(bounds.height)
        let maskStepY = Float(mask.count) / Float(bounds.height)
        var sourceY = topOffset * sourceStepY, maskY = topOffset * maskStepY
        var covered = false
        for y in rows {
            let row = source[min(Int((Double(sourceY) * 65536 + 0.5).rounded(.down)) >> 16, source.count - 1)]
            let maskRow = mask[min(Int((Double(maskY) * 65536 + 0.5).rounded(.down)) >> 16, mask.count - 1)]
            for (i, x) in columns.pixels.enumerated() {
                let sx = (Int(columns.firstFixed) + i * Int(columns.stepFixed)) >> 16
                let mx = (Int(maskColumns.firstFixed) + i * Int(maskColumns.stepFixed)) >> 16
                let pixel = row[min(sx, sourceWidth - 1)]
                guard pixel.w != 0 else { continue }
                let value = TwoTexturePixel.command3Mask(sample: maskRow[min(mx, maskWidth - 1)].x,
                    threshold: prepared.threshold, gain: prepared.gain, inverted: prepared.inverted)
                let weight = (Int(value) >> 1) + (Int(value) >> 7)
                let alpha = (Int(pixel.w) * weight) >> 7
                guard (alpha * Int(tint.multiplier.w)) >> 7 > 0 else { continue }
                canvas[y][x] = TwoTexturePixel.blendOntoTarget(
                    source: SIMD4(Int16(pixel.x), Int16(pixel.y), Int16(pixel.z), Int16(alpha)),
                    target: canvas[y][x], multiplier: tint.multiplier, additive: tint.additive)
                covered = true
            }
            sourceY += sourceStepY
            maskY += maskStepY
        }
        return covered
    }

    /// Explicit preview candidate for the audited center-text type-10 path.
    /// The direct command-3 mask is known; branch selection, filtering and
    /// final destination blending remain unverified against the original.
    private func centerTextTransitionInputs(_ key: MotionKey, data: Data) throws
        -> (fade: [[SIMD4<UInt8>]], threshold: Int16, gain: Int16, inverted: Bool) {
        let digest = ImageMemberRecipe.digest(data)
        guard digest == "97bb05fa8aaaff094f9ef12978d6fca0c7af6bd3081a01bbedd7ae5c02902a68",
              key.type == 10, key.blend == 0, key.sampling == 2,
              key.texture_numbers == [0, 1], key.source_areas == [[0, 0, 0, 0], [0, 0, 0, 0]],
              let anchor = key.literalAnchorRatio, anchor.x == 0.5, anchor.y == 0.5,
              let transform = axisAlignedState([key]), transform.x == 0, transform.y == 0,
              transform.scaleX == 1, transform.scaleY == 1, key.sampledOpacity == 255,
              let input = key.dual_texture_raw_inputs, input.layout == "ablayer18",
              input.output_b1 == 0, input.output_ac == 0, input.output_b2 == 0,
              (input.key_cc == 4 || input.key_cc == 132), let value = key.sampledDualTransferValue,
              let prepared = TwoTexturePixel.command3Threshold(value: value, rawMode: UInt32(input.key_cc)),
              let textures = texturesByContainer[digest], let surfaceMember = textures[0],
              surfaceMember.name?.lowercased().hasPrefix("*messurface") == true,
              let fadeMember = textures[1], fadeMember.name?.lowercased() == "fade.png" else {
            throw ResourceError.rejected("center_transition_inputs_unsupported")
        }
        let fade = try ResourceImage.decode(fadeMember.payload(data)).opaqueCanvas(over: CGColor(gray: 0, alpha: 1))
        guard let width = fade.first?.count, width > 0, fade.allSatisfy({ $0.count == width }) else {
            throw ResourceError.rejected("center_transition_texture_bounds")
        }
        return (fade, prepared.threshold, prepared.gain, prepared.inverted)
    }

    private static func centerTextFadeSample(_ fade: [[SIMD4<UInt8>]], x: Int, y: Int,
                                             width: Int, height: Int) -> UInt8 {
        // Local bilinear candidate. The original renderer's sampling branch remains unresolved.
        let fadeWidth = fade[0].count
        let fx = max(0, min(Double(fadeWidth - 1), (Double(x) + 0.5) * Double(fadeWidth) / Double(width) - 0.5))
        let fy = max(0, min(Double(fade.count - 1), (Double(y) + 0.5) * Double(fade.count) / Double(height) - 0.5))
        let ax = Int(fx), ay = Int(fy), bx = min(ax + 1, fadeWidth - 1), by = min(ay + 1, fade.count - 1)
        let dx = fx - Double(ax), dy = fy - Double(ay)
        let upper = Double(fade[ay][ax].x) * (1 - dx) + Double(fade[ay][bx].x) * dx
        let lower = Double(fade[by][ax].x) * (1 - dx) + Double(fade[by][bx].x) * dx
        return UInt8(clamping: Int((upper * (1 - dy) + lower * dy).rounded()))
    }

    package func centerTextTransitionMaskCandidate(_ key: MotionKey, container data: Data,
                                                  width: Int, height: Int) throws -> CGImage {
        guard (1...4096).contains(width), (1...4096).contains(height), height <= 4_194_304 / width else {
            throw ResourceError.rejected("center_transition_texture_bounds")
        }
        let prepared = try centerTextTransitionInputs(key, data: data)
        var coverage = Data(count: width * height)
        coverage.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for y in 0..<height {
                for x in 0..<width {
                    let sample = Self.centerTextFadeSample(prepared.fade, x: x, y: y, width: width, height: height)
                    let mask = TwoTexturePixel.command3Mask(sample: sample, threshold: prepared.threshold,
                                                            gain: prepared.gain, inverted: prepared.inverted)
                    let weight = (Int(mask) >> 1) + (Int(mask) >> 7)
                    bytes[y * width + x] = UInt8(clamping: (weight * 255 + 64) >> 7)
                }
            }
        }
        guard let provider = CGDataProvider(data: coverage as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent) else {
            throw ResourceError.rejected("center_transition_mask_allocation")
        }
        return image
    }

    package func drawCenterTextTransitionCandidate(_ key: MotionKey, container data: Data,
                                                    messageSurface: Data, origin: SIMD2<Int>,
                                                    canvas: inout [[SIMD4<UInt8>]]) throws -> Bool {
        let prepared = try centerTextTransitionInputs(key, data: data)
        guard let canvasWidth = canvas.first?.count, (1...4096).contains(canvasWidth),
              (1...4096).contains(canvas.count), canvas.count <= 4_194_304 / canvasWidth,
              canvas.allSatisfy({ $0.count == canvasWidth }) else {
            throw ResourceError.rejected("center_transition_inputs_unsupported")
        }
        let source = try ResourceImage.straightPNGPixels(messageSurface)
        guard let sourceWidth = source.first?.count, (1...4096).contains(sourceWidth),
              (1...4096).contains(source.count), source.count <= 4_194_304 / sourceWidth,
              source.allSatisfy({ $0.count == sourceWidth }) else {
            throw ResourceError.rejected("center_transition_texture_bounds")
        }
        let left = Int((Double(origin.x) - Double(sourceWidth) * 0.5).rounded())
        let top = Int((Double(origin.y) - Double(source.count) * 0.5).rounded())
        let x0 = max(0, left), y0 = max(0, top)
        let x1 = min(canvasWidth, left + sourceWidth), y1 = min(canvas.count, top + source.count)
        guard x0 < x1, y0 < y1 else { return false }
        var covered = false
        for y in y0..<y1 {
            for x in x0..<x1 {
                let localX = x - left, localY = y - top
                let pixel = source[localY][localX]
                guard pixel.w > 0 else { continue }
                let sample = Self.centerTextFadeSample(prepared.fade, x: localX, y: localY,
                                                       width: sourceWidth, height: source.count)
                let mask = TwoTexturePixel.command3Mask(sample: sample,
                    threshold: prepared.threshold, gain: prepared.gain, inverted: prepared.inverted)
                let weight = (Int(mask) >> 1) + (Int(mask) >> 7)
                let alpha = (Int(pixel.w) * weight) >> 7
                guard alpha > 0 else { continue }
                covered = true
                canvas[y][x] = TwoTexturePixel.blendOntoTarget(
                    source: SIMD4(Int16(pixel.x), Int16(pixel.y), Int16(pixel.z), Int16(alpha)), target: canvas[y][x])
            }
        }
        return covered
    }

    /// Draw a full type-11 PNG pair over the existing pixels of a clipped canvas.
    @discardableResult
    package func drawFullTwoTextureKey(_ key: MotionKey, container data: Data,
                                      boundTextures: [Int32: (data: Data, location: ScriptLocation)] = [:],
                                      origin: SIMD2<Int>,
                                      canvas: inout [[SIMD4<UInt8>]]) throws -> Bool {
        guard let canvasWidth = canvas.first?.count, (1...8192).contains(canvasWidth),
              (1...8192).contains(canvas.count), canvas.count <= 16_777_216 / canvasWidth,
              canvas.allSatisfy({ $0.count == canvasWidth }),
              (-32768...32767).contains(origin.x), (-32768...32767).contains(origin.y) else {
            throw ResourceError.rejected("unsupported_two_texture_canvas")
        }
        guard key.type == 11, key.sampling == 0, key.blend == 0,
              key.opacity_mode_input == 0, let multiplierAlpha = key.sampledOpacity,
              let inputs = key.type11_color_inputs, inputs.count == 3,
              (0...0xffffff).contains(inputs[0]), (0...0xffffff).contains(inputs[1]),
              let rawWeight = UInt8(exactly: inputs[2]),
              let slots = key.texture_numbers, slots.count == 2,
              let textures = texturesByContainer[ImageMemberRecipe.digest(data)],
              let firstMember = textures[Int(slots[0])], let secondMember = textures[Int(slots[1])],
              firstMember.image_anchor_words == [0, 0, 0],
              secondMember.image_anchor_words == [0, 0, 0] else {
            throw ResourceError.rejected("unsupported_two_texture_key")
        }
        func pixels(_ slot: Int32, _ member: ImageMemberRecipe) throws -> [[SIMD4<UInt8>]] {
            guard let bound = boundTextures[slot] else {
                return try ResourceImage.straightPNGPixels(member.payload(data))
            }
            guard bound.data.count <= 16 * 1024 * 1024,
                  bound.data.count == bound.location.byteLength,
                  ImageMemberRecipe.digest(bound.data) == bound.location.rangeSHA256 else {
                throw ResourceError.rejected("two_texture_bound_member_identity")
            }
            if InventoryScanner.signature(bound.data) == "JPEG" {
                return try ResourceImage.decode(bound.data).opaqueCanvas(over: CGColor(gray: 0, alpha: 1))
            }
            return try ResourceImage.straightPNGPixels(bound.data)
        }
        let first = try pixels(slots[0], firstMember)
        let second = try pixels(slots[1], secondMember)
        let colors = TwoTexturePixel.scannerColors(additiveRGB: UInt32(inputs[0]),
            multiplierRGB: UInt32(inputs[1]), multiplierAlpha: multiplierAlpha)
        guard let firstRow = first.first, let secondRow = second.first,
              let geometry = fullTwoTextureGeometry(key,
                  first: CGSize(width: firstRow.count, height: first.count),
                  second: CGSize(width: secondRow.count, height: second.count), origin: .zero),
              (0...1).contains(geometry.scanSelector) else {
            throw ResourceError.rejected("unsupported_two_texture_geometry")
        }
        // 0x53ed38 advances both equal-span sources by one pixel. The same
        // rectangle sampler yields unit steps when both sources match the target.
        let size = SIMD2(Int(geometry.target.width), Int(geometry.target.height))
        let left = max(0, origin.x), top = max(0, origin.y)
        let right = min(canvasWidth, origin.x + size.x), bottom = min(canvas.count, origin.y + size.y)
        guard left < right, top < bottom else { return false }
        let columns = left..<right
        let rows = top..<bottom
        var target = rows.map { Array(canvas[$0][columns]) }
        guard TwoTexturePixel.drawFullTextures(first: first, second: second, fullSize: size,
                  clippedOrigin: SIMD2(left - origin.x, top - origin.y),
                  packedWeights: TwoTexturePixel.command4Weights(UInt32(rawWeight)),
                  multiplier: colors.multiplier, additive: colors.additive, target: &target) else {
            throw ResourceError.rejected("unsupported_two_texture_geometry")
        }
        for (index, row) in rows.enumerated() {
            canvas[row].replaceSubrange(columns, with: target[index])
        }
        return true
    }

    /// Candidate for the audited untextured white flash at its default dimension inputs.
    package func isEmptyFlashTexture(_ key: MotionKey, layer: ScriptMachine.StaticImageLayer) -> Bool {
        let container = layer.resource
        let auditedLength: Int
        let textureCommand: Int32
        switch container.rangeSHA256 {
        case "dea47b18a5dac17a733523ca0a8c00167bf24217b168bf5330e8f11097f0d354":
            auditedLength = 766
            textureCommand = 4
        case "1ac81465631f953bcd762639ea41a940a5c9ae1bc42ce438fdf776a88f4ab497":
            auditedLength = 514
            textureCommand = 4
        case "7f71b227e46a73da8b74bb720dafc1875ff971eaf85e1dc10a12a5a9a51e69c1":
            auditedLength = 684
            textureCommand = 2
        default:
            return false
        }
        // These identical descriptors have no payload or surface name. A zero
        // rectangle and no texture binding leave the submitted quad degenerate.
        return container.byteOffset == 0 && container.byteLength == auditedLength &&
            container.sourceSHA256 == container.rangeSHA256 &&
            layer.selectedMember == 0 && !layer.unappliedTransform && layer.boundRasterPreview == nil &&
            layer.boundTextureLocations[0] == nil && embeddedTexture(container, slot: 0) == nil &&
            key.type == textureCommand && key.offset == 87 && key.texture_numbers?.first == 0 &&
            key.sampledFirstSourceArea == [0, 0, 0, 0]
    }

    package func whiteFlashPreview(_ key: MotionKey, container: ScriptLocation) -> (size: SIMD2<Int>, alpha: UInt8, additive: Bool)? {
        let additive = container.rangeSHA256 == "7f71b227e46a73da8b74bb720dafc1875ff971eaf85e1dc10a12a5a9a51e69c1"
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              key.type == 1, key.blend == (additive ? 7 : 1), key.sampling == 0,
              let alpha = key.sampledOpacity, key.type1_color_inputs == [0xffffff, 0xffffff],
              let size = entriesByContainer[container.sourceSHA256]?.compactMap(\.motion_canvas_inputs).first,
              size.width == 1280, size.height == 720 else { return nil }
        switch container.rangeSHA256 {
        case "dea47b18a5dac17a733523ca0a8c00167bf24217b168bf5330e8f11097f0d354":
            guard key.offset == 5649, key.opacity_mode_input == 0, alpha == 255,
                  key.transform_fields?["0x90"] == 0x10000107,
                  key.transform_fields?["0x94"] == 0x10000108 else { return nil }
        case "fec9d49e9c5fe248bb6ec76d6c60b87f93c87ed70533a9c829c6e8621d811370":
            guard key.offset == 5298, key.opacity_mode_input == 1,
                  key.transform_fields?["0x90"] == 1280,
                  key.transform_fields?["0x94"] == 720 else { return nil }
        case "1ac81465631f953bcd762639ea41a940a5c9ae1bc42ce438fdf776a88f4ab497":
            guard [762, 924].contains(key.offset), key.opacity_mode_input == 1,
                  key.transform_fields?["0x90"] == 0x10000107,
                  key.transform_fields?["0x94"] == 0x10000108 else { return nil }
        case "7f71b227e46a73da8b74bb720dafc1875ff971eaf85e1dc10a12a5a9a51e69c1":
            guard key.offset == 5298, key.opacity_mode_input == 1,
                  key.transform_fields?["0x90"] == 0x10000107,
                  key.transform_fields?["0x94"] == 0x10000108 else { return nil }
        default:
            return nil
        }
        return (SIMD2(size.width, size.height), alpha, additive)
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
        guard !matches.isEmpty else { return nil }
        guard matches.count == 1, let member = matches.first,
              member.offset >= 0, member.length > 0,
              member.offset <= container.byteLength,
              member.length <= container.byteLength - member.offset else {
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

private struct ImageLayerClockKey: Decodable, Sendable {
    let time: Int32
    let time_control_inputs: [Int32]?
}

private struct ImageMemberRecipe: Decodable, Sendable {
    struct MotionCanvasInputs: Decodable, Sendable {
        let width: Int
        let height: Int
    }
    struct FrameReference: Decodable, Sendable {
        let offset: Int
        let length: Int
        let sha256: String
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
