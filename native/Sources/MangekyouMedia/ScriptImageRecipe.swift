import Foundation
import CryptoKit
import CoreGraphics
import MangekyouCore

public struct ScriptImageRecipe: Decodable, Sendable {
    private final class RecipeStore: @unchecked Sendable {
        let lock = NSLock()
        let dynamicEnabled: Bool
        let dynamicLoader: (@Sendable (String) throws -> Data)?
        var entriesByContainer: [String: [ImageMemberRecipe]]
        var texturesByContainer: [String: [Int: ImageMemberRecipe]]
        var validTimelines: [String: [Int: [[MotionKey]]]]
        var validClockTimelines: [String: [Int: [[ImageLayerClockKey]]]]
        var attemptedDigests: Set<String> = []

        init(entries: [ImageMemberRecipe],
             dynamicEnabled: Bool = false,
             dynamicLoader: (@Sendable (String) throws -> Data)? = nil) {
            self.dynamicEnabled = dynamicEnabled
            self.dynamicLoader = dynamicLoader
            let grouped = Dictionary(grouping: entries, by: \.container_sha256)
            self.entriesByContainer = grouped
            self.validClockTimelines = Self.buildValidClockTimelines(grouped)
            self.texturesByContainer = Self.buildTexturesByContainer(grouped)
            self.validTimelines = Self.buildValidTimelines(grouped)
        }

        private static func buildValidClockTimelines(
            _ grouped: [String: [ImageMemberRecipe]]
        ) -> [String: [Int: [[ImageLayerClockKey]]]] {
            grouped.compactMapValues { members in
                members.first { $0.motion_clock_timelines != nil }?.motion_clock_timelines?.filter { _, layers in
                    (1...256).contains(layers.count) && layers.allSatisfy { layer in
                        (1...255).contains(layer.count) && (layer.first?.time ?? -1) >= 0 &&
                            zip(layer, layer.dropFirst()).allSatisfy { $0.time < $1.time } &&
                            layer.allSatisfy { $0.time_control_inputs?.count == 4 }
                    }
                }
            }
        }

        private static func buildTexturesByContainer(
            _ grouped: [String: [ImageMemberRecipe]]
        ) -> [String: [Int: ImageMemberRecipe]] {
            grouped.mapValues { members in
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
        }

        private static func buildValidTimelines(
            _ grouped: [String: [ImageMemberRecipe]]
        ) -> [String: [Int: [[MotionKey]]]] {
            grouped.compactMapValues { members in
                members.first { $0.motion_timelines != nil }?.motion_timelines?.filter { _, layers in
                    (1...256).contains(layers.count) && layers.allSatisfy { layer in
                        (1...255).contains(layer.count) && (layer.first?.time ?? -1) >= 0 &&
                            zip(layer, layer.dropFirst()).allSatisfy { $0.time < $1.time }
                    }
                }
            }
        }

        func insert(entries: [ImageMemberRecipe], for digest: String) {
            let grouped = Dictionary(grouping: entries, by: \.container_sha256)
            let clocks = Self.buildValidClockTimelines(grouped)
            let textures = Self.buildTexturesByContainer(grouped)
            let timelines = Self.buildValidTimelines(grouped)
            lock.lock()
            defer { lock.unlock() }
            attemptedDigests.insert(digest)
            for (k, v) in grouped where entriesByContainer[k] == nil {
                entriesByContainer[k] = v
            }
            for (k, v) in clocks where validClockTimelines[k] == nil {
                validClockTimelines[k] = v
            }
            for (k, v) in textures where texturesByContainer[k] == nil {
                texturesByContainer[k] = v
            }
            for (k, v) in timelines where validTimelines[k] == nil {
                validTimelines[k] = v
            }
        }
    }

    private let store: RecipeStore

    var entriesByContainer: [String: [ImageMemberRecipe]] {
        if !store.dynamicEnabled { return store.entriesByContainer }
        store.lock.lock()
        defer { store.lock.unlock() }
        return store.entriesByContainer
    }

    var texturesByContainer: [String: [Int: ImageMemberRecipe]] {
        if !store.dynamicEnabled { return store.texturesByContainer }
        store.lock.lock()
        defer { store.lock.unlock() }
        return store.texturesByContainer
    }

    var validTimelines: [String: [Int: [[MotionKey]]]] {
        if !store.dynamicEnabled { return store.validTimelines }
        store.lock.lock()
        defer { store.lock.unlock() }
        return store.validTimelines
    }

    var validClockTimelines: [String: [Int: [[ImageLayerClockKey]]]] {
        if !store.dynamicEnabled { return store.validClockTimelines }
        store.lock.lock()
        defer { store.lock.unlock() }
        return store.validClockTimelines
    }

    func ensureParsed(data: Data, digest: String) {
        guard store.dynamicEnabled, AbmpContainerParser.isAbmp(data) else { return }
        store.lock.lock()
        let alreadyHandled = store.entriesByContainer[digest] != nil || store.attemptedDigests.contains(digest)
        store.lock.unlock()
        guard !alreadyHandled else { return }
        let entries = (try? AbmpRecipeBuilder.buildRecipes(from: data)) ?? []
        store.insert(entries: entries, for: digest)
    }

    func ensureParsed(container: ScriptLocation) {
        guard store.dynamicEnabled, let loader = store.dynamicLoader else { return }
        let digest = container.sourceSHA256
        store.lock.lock()
        let alreadyHandled = store.entriesByContainer[digest] != nil || store.attemptedDigests.contains(digest)
        store.lock.unlock()
        guard !alreadyHandled else { return }
        guard let data = try? loader(container.sourceFile),
              ImageMemberRecipe.digest(data) == digest else {
            store.insert(entries: [], for: digest)
            return
        }
        ensureParsed(data: data, digest: digest)
    }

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
        store = RecipeStore(entries: [])
    }

    public init(dynamicLoader: (@Sendable (String) throws -> Data)? = nil) {
        store = RecipeStore(entries: [], dynamicEnabled: true, dynamicLoader: dynamicLoader)
    }

    public init(from decoder: Decoder) throws {
        let entries = try decoder.singleValueContainer().decode([ImageMemberRecipe].self)
        store = RecipeStore(entries: entries)
    }

    public func motionKeyTypes(_ container: ScriptLocation, selectedMember: Int32) -> [Int32]? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256 else { return nil }
        ensureParsed(container: container)
        return entriesByContainer[container.sourceSHA256]?.first(where: {
            $0.motion_key_types != nil
        })?.motion_key_types?[Int(selectedMember)]
    }

    public func embeddedTexture(_ container: ScriptLocation, slot: Int32) -> (name: String, hasZeroAnchorOffset: Bool, size: CGSize?, location: ScriptLocation)? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256 else { return nil }
        ensureParsed(container: container)
        guard let member = texturesByContainer[container.sourceSHA256]?[Int(slot)],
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
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256 else { return false }
        ensureParsed(container: container)
        guard let words = texturesByContainer[container.sourceSHA256]?[Int(slot)]?.image_anchor_words else { return false }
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
        ensureParsed(container: container)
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

            init(layout: String, outputB1: Int32, outputAC: Int32, outputB2: Int32, keyC8: Int32, keyCC: Int32) {
                self.layout = layout
                self.output_b1 = outputB1
                self.output_ac = outputAC
                self.output_b2 = outputB2
                self.key_c8 = keyC8
                self.key_cc = keyCC
            }
        }
        public let time: Int32
        public let type: Int32
        public let offset: Int
        public let dual_texture_raw_inputs: DualTextureRawInputs?
        public internal(set) var sampledDualTransferValue: Int32?
        let blend: Int32?
        let sampling: UInt8?
        let type1_color_inputs: [UInt32]?
        let type4_color_inputs: [UInt32]?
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

            init(action: Int32, mode: UInt8, value: Int32) {
                self.action = action
                self.mode = mode
                self.value = value
            }
        }
        let nested_motion_input: NestedMotionInput?
        let nested_literal_draw_state: Bool?
        let nested_literal_draw_state_at_key: Bool?
        var sampledNestedDrawStateIsLiteral = false
        struct NestedColorCurve: Decodable, Sendable {
            let mode: UInt8
            let strength: Int32
            let additive: UInt32
            let multiplier: UInt32
            let transfer: Int32?

            init(mode: UInt8, strength: Int32, additive: UInt32, multiplier: UInt32, transfer: Int32? = nil) {
                self.mode = mode
                self.strength = strength
                self.additive = additive
                self.multiplier = multiplier
                self.transfer = transfer
            }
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
        package var sampledRotationZ: Double?
        var auditedClickRotation = false
        var rotationUnsupported = false
        var sampledMaskScale: SIMD2<Double>?
        var translationUnsupported = false
        var sampledOpacity: UInt8?
        /// The first source rectangle after supported literal sampling; nil means unresolved.
        public internal(set) var sampledFirstSourceArea: [Float]?

        enum CodingKeys: String, CodingKey {
            case time, type, offset, texture_numbers, source_areas, transform_fields, blend, sampling, type1_color_inputs, type4_color_inputs, type11_color_inputs, dual_texture_raw_inputs
            case literal_opacity_input, opacity_mode_input, source_area_mode_input, source_area_interpolation_flag
            case source_area_strength_input
            case anchor_ratio_inputs, position_mode_input, position_strength_input
            case time_control_inputs, nested_motion_input, nested_literal_draw_state, nested_literal_draw_state_at_key
            case nested_color_curve, nested_mask_mode, type20_input, particle_raster_mode
        }

        init(time: Int32,
             type: Int32,
             offset: Int,
             dualTextureRawInputs: DualTextureRawInputs? = nil,
             blend: Int32? = nil,
             sampling: UInt8? = nil,
             type1ColorInputs: [UInt32]? = nil,
             type4ColorInputs: [UInt32]? = nil,
             type11ColorInputs: [Int32]? = nil,
             textureNumbers: [Int32]? = nil,
             sourceAreas: [[Int32]]? = nil,
             transformFields: [String: Int32]? = nil,
             anchorRatioInputs: [Int32]? = nil,
             literalOpacityInput: UInt8? = nil,
             opacityModeInput: UInt8? = nil,
             sourceAreaModeInput: UInt8? = nil,
             sourceAreaInterpolationFlag: Bool? = nil,
             sourceAreaStrengthInput: Int32? = nil,
             positionModeInput: UInt8? = nil,
             positionStrengthInput: Int32? = nil,
             timeControlInputs: [Int32]? = nil,
             nestedMotionInput: NestedMotionInput? = nil,
             nestedLiteralDrawState: Bool? = nil,
             nestedLiteralDrawStateAtKey: Bool? = nil,
             nestedColorCurve: NestedColorCurve? = nil,
             nestedMaskMode: UInt32? = nil,
             type20Input: Type20Motion.Input? = nil,
             particleRasterMode: Type20Motion.RasterMode? = nil) {
            self.time = time
            self.type = type
            self.offset = offset
            self.dual_texture_raw_inputs = dualTextureRawInputs
            self.blend = blend
            self.sampling = sampling
            self.type1_color_inputs = type1ColorInputs
            self.type4_color_inputs = type4ColorInputs
            self.type11_color_inputs = type11ColorInputs
            self.texture_numbers = textureNumbers
            self.source_areas = sourceAreas
            self.transform_fields = transformFields
            self.anchor_ratio_inputs = anchorRatioInputs
            self.literal_opacity_input = literalOpacityInput
            self.opacity_mode_input = opacityModeInput
            self.source_area_mode_input = sourceAreaModeInput
            self.source_area_interpolation_flag = sourceAreaInterpolationFlag
            self.source_area_strength_input = sourceAreaStrengthInput
            self.position_mode_input = positionModeInput
            self.position_strength_input = positionStrengthInput
            self.time_control_inputs = timeControlInputs
            self.nested_motion_input = nestedMotionInput
            self.nested_literal_draw_state = nestedLiteralDrawState
            self.nested_literal_draw_state_at_key = nestedLiteralDrawStateAtKey
            self.nested_color_curve = nestedColorCurve
            self.nested_mask_mode = nestedMaskMode
            self.type20_input = type20Input
            self.particle_raster_mode = particleRasterMode
        }
    }

    public func hasNoActiveDrawKey(_ container: ScriptLocation, selectedMember: Int32, time: Int32) -> Bool {
        // A known timeline emits nothing before its first key. Type 0 also emits no draw (0x587a32).
        motionKeys(container, selectedMember: selectedMember, time: time)?
            .allSatisfy { $0.type == 0 } == true
    }

    public func motionKeys(_ container: ScriptLocation, selectedMember: Int32, time: Int32) -> [MotionKey]? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256 else { return nil }
        ensureParsed(container: container)
        guard let layers = validTimelines[container.sourceSHA256]?[Int(selectedMember)] else { return nil }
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
              ImageMemberRecipe.digest(data) == container.sourceSHA256 else {
            throw ResourceError.rejected("imoavi_noise_frame_outside_profile")
        }
        ensureParsed(data: data, digest: container.sourceSHA256)
        guard let member = texturesByContainer[container.sourceSHA256]?[1],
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
              container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256 else { return nil }
        ensureParsed(container: container)
        guard let layers = validTimelines[container.sourceSHA256]?[Int(selectedMember)],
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
              container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256 else { return nil }
        ensureParsed(container: container)
        guard let layers = validTimelines[container.sourceSHA256]?[Int(selectedMember)] else { return nil }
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
        guard time.isFinite, container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256 else { return nil }
        ensureParsed(container: container)
        guard let layers = validTimelines[container.sourceSHA256]?[Int(selectedMember)] else { return nil }
        return sampleMotion(layers, container: container, selectedMember: selectedMember, time: Double(time))
    }

    package func samplePartialMotion(_ container: ScriptLocation, selectedMember: Int32, time: Int32) -> [MotionKey]? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256 else { return nil }
        ensureParsed(container: container)
        guard let layers = entriesByContainer[container.sourceSHA256]?.first(where: {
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
        ensureParsed(container: container)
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
        ensureParsed(data: data, digest: digest)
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
        try choiceButtonPayload(data, textureSlot: hovered ? 1 : 0)
    }

    public func choiceButtonPayload(_ data: Data, textureSlot: Int32) throws -> Data {
        guard textureSlot == 0 || textureSlot == 1 else {
            throw ResourceError.rejected("choice_button_texture_slot_unmapped")
        }
        let digest = ImageMemberRecipe.digest(data)
        ensureParsed(data: data, digest: digest)
        let members = entriesByContainer[digest] ?? []
        let name = textureSlot == 1 ? "選択肢_on.png" : "選択肢_off.png"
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
        ensureParsed(data: data, digest: digest)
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
            ensureParsed(data: data, digest: digest)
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
        ensureParsed(container: container)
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
        ensureParsed(container: container)
        return entriesByContainer[container.sourceSHA256]?.first { $0.extended_scalar_values != nil }?.extended_scalar_values
    }

    package func motionUpdateThreshold(_ container: ScriptLocation) -> Int32? {
        ensureParsed(container: container)
        return entriesByContainer[container.sourceSHA256]?.compactMap(\.motion_update_threshold).first?.effective_value
    }

    public func motionDurationInputs(_ container: ScriptLocation) -> (duration: Int32, loopStart: Int32)? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256 else { return nil }
        ensureParsed(container: container)
        guard let input = entriesByContainer[container.sourceSHA256]?.compactMap(\.motion_duration_inputs).first else {
            return nil
        }
        return (input.duration, input.loop_start)
    }

    public func motionCanvasInputs(_ container: ScriptLocation) -> (width: Int32, height: Int32)? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256 else { return nil }
        ensureParsed(container: container)
        guard let input = entriesByContainer[container.sourceSHA256]?.compactMap(\.motion_canvas_inputs).first,
              let width = Int32(exactly: input.width), let height = Int32(exactly: input.height) else { return nil }
        return (width, height)
    }

    public func motionNames(_ container: ScriptLocation) -> [String]? {
        ensureParsed(container: container)
        return entriesByContainer[container.sourceSHA256]?.first { $0.motion_name_candidates != nil }?.motion_name_candidates
    }

    public func memoLines(_ container: ScriptLocation) -> [String]? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256 else { return nil }
        ensureParsed(container: container)
        return entriesByContainer[container.sourceSHA256]?.first { $0.memo_lines != nil }?.memo_lines
    }

    public func motionLayerFlags(_ container: ScriptLocation, selectedMember: Int32) -> [UInt8]? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256 else { return nil }
        ensureParsed(container: container)
        guard let values = entriesByContainer[container.sourceSHA256]?.first(where: {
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
              container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256 else { return nil }
        ensureParsed(container: container)
        guard let layers = validClockTimelines[container.sourceSHA256]?[Int(selectedMember)] else { return nil }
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
            // 0x59efed reads only the control byte at +0xd0. For mode zero
            // it stores the selected key and goes directly to the next layer.
            // Unused parameters (e.g. K07's +0xd4 = 1) do not cause a jump.
            if activeControl.first == 0 || heldSoundCue {
                times[index] = min(next, endTime)
                continue
            }
            // The native control-1 branch uses a literal target index when the
            // remaining control operands are zero; Title 01 0x004e64a3 holds
            // targetTime without carrying excess time when targetIndex == active.
            guard activeControl.count == 4, activeControl[0] == 1,
                  activeControl[2] == 0, activeControl[3] == 0,
                  layer.indices.contains(Int(activeControl[1])) else { return nil }
            let targetIndex = Int(activeControl[1])
            let target = layer[targetIndex]
            let controlTime = Float(layer[active].time)
            let targetTime = Float(target.time)
            if targetIndex == active {
                times[index] = targetTime
                continue
            }
            guard targetTime < controlTime,
                  layer[..<active].filter({ Float($0.time) > targetTime }).allSatisfy({
                      $0.time_control_inputs?.first == 0
                  }) else { return nil }
            let destination = Double(targetTime) + (Double(next) - Double(controlTime))
            guard destination >= 0, destination < Double(controlTime),
                  destination <= Double(exactLimit),
                  layer.filter({ Float($0.time) > targetTime && Double($0.time) <= destination })
                      .allSatisfy({ $0.time_control_inputs?.first == 0 }) else { return nil }
            times[index] = Float(destination)
        }
        return (times.map { Int32(bitPattern: $0.bitPattern) },
                remaining.map { Int32(bitPattern: $0.bitPattern) })
    }
}
