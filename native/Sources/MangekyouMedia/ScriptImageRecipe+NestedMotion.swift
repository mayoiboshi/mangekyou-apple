import Foundation
import CryptoKit
import CoreGraphics
import MangekyouCore

extension ScriptImageRecipe {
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

    struct DirectNestedDrawState {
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
            case texture(MotionKey, DirectNestedDrawState, Data, [Int32: Data])
            case particle(Int, Type20Motion.Raster)
            case titleFade(SIMD4<UInt8>)
        }
        let childIndex: Int
        let depth: Double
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

        func pixels(key: String, decode: () throws -> [[SIMD4<UInt8>]]) rethrows -> [[SIMD4<UInt8>]] {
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
                                               boundTextures: [Int32: Data] = [:],
                                               textureCache: TexturePixelsCache? = nil,
                                               canvas: inout [[SIMD4<UInt8>]]) throws -> DirectNestedMotionPreview {
        let container = layer.resource
        guard container.byteOffset == 0, container.byteLength == data.count,
              container.sourceSHA256 == container.rangeSHA256,
              ImageMemberRecipe.digest(data) == container.sourceSHA256,
              boundTextures.count <= 32,
              boundTextures.allSatisfy({ (0...255).contains($0.key) && !$0.value.isEmpty &&
                  $0.value.count <= 32 * 1024 * 1024 }),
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
            layer.filterOverrides.isEmpty && (layer.textureFilter == nil || layer.textureFilter == 0) &&
            hostScale.x > 0 && hostScale.y > 0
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
                guard let state else { throw ResourceError.rejected("type20_parent_transform_unresolved") }
                guard let input = key.sampledType20Input else { throw ResourceError.rejected("type20_area_or_clock_unresolved") }
                guard let opacity = key.sampledOpacity else { throw ResourceError.rejected("type20_opacity_unresolved") }
                guard let textureSlot = key.texture_numbers?.first, let sprite = slots?[Int(textureSlot)] else {
                    throw ResourceError.rejected("type20_sprite_slot_unresolved")
                }
                let tableResult = randomTable ?? Result { try Type20Motion.RandomTable(particleTable()) }
                randomTable = tableResult
                let (track, draws, resolved) = try prepareType20Track(input, key: key, slot: textureSlot, sprite: sprite,
                    parentData: payload, parentLocation: location, table: tableResult.get(),
                    state: state, opacity: UInt8(Int(opacity) * Int(state.opacity) / 255),
                    childIndex: index, viewportCenter: SIMD2(Float(canvas.first?.count ?? 0), Float(canvas.count)) * 0.5,
                    textureCache: textureCache)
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
            // Both keyframes rotate X by -90 degrees. The entering mesh still
            // has nonzero Y scale, so each vertex has its own projected depth.
            let entering = location.rangeSHA256 == "564aa009b8359d71ffe98c94188decedd184cafed8a335e99831140da7e02ca3" &&
                key.offset == 230 && key.sampledTitleMeshScale != nil && !key.translationUnsupported
            let settled = key.offset == 670 && key.sampledNestedDrawStateIsLiteral
            let alternateModel = child.sha256 == "32d706acb2f8d9792724fbc78675c3ac72996438d965b69e5c2315008b2377f6"
            if child.sha256 == "a70b1d393ee66339b4da7cf9c7e7584f3167000e9066ecd929ec4e2667177526" || alternateModel,
               let state, entering || settled,
               key.sampledOpacity == 255, key.transform_fields?["0x9c"] == -90,
               activeKeys.count == 1, let meshKey = activeKeys.first, meshKey.offset == 87,
               meshKey.type == 18, meshKey.texture_numbers == [0, 0], meshKey.sampledOpacity == 255,
               let model = child.model_slots?[0], let texture = model.default_textures[1] {
                let scale = key.sampledTitleMeshScale ?? SIMD3(0.5, 0, 0.5)
                let offsetY = entering ? (key.sampledTranslation?.y ?? 100) : 360
                let center = SIMD2(Double(canvas.first?.count ?? 0), Double(canvas.count)) * 0.5
                let modelBytes = try model.reference.checkedBytes(childData)
                guard modelBytes.sha256Hex == "5ee8005927b62b6aef6643b9fe0551c49eccf674dcd73b5144faa0aec7a1b376",
                      texture.sha256 == (alternateModel
                          ? "31aadd5f93ced9abde5604806399a826f54bb2281a5e9f48fa139addf59a8b9b"
                          : "4f850819f86d76652e573a17e6cf09b163f4a1845ce70f6f9535e8a77003688f") else {
                    throw ResourceError.rejected("title_model_member_identity")
                }
                let pixels = try ResourceImage.straightPNGPixels(texture.checkedBytes(childData))
                guard pixels.count == 720, pixels.first?.count == 1280 else {
                    throw ResourceError.rejected("title_model_texture_dimensions")
                }
                try modelBytes.withUnsafeBytes { bytes in
                    func integer(_ offset: Int) -> Int {
                        Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
                    }
                    func number(_ offset: Int) -> Float { Float(bitPattern: UInt32(integer(offset))) }
                    for face in 0..<64 {
                        let base = 1269 + 148 * face
                        guard integer(base) == 4, integer(base + 4) == 0 else {
                            throw ResourceError.rejected("title_model_face_shape")
                        }
                        var points: [SIMD2<Float>] = [], uv: [SIMD2<Float>] = []
                        for corner in 0..<4 {
                            let vertex = integer(base + 8 + 4 * corner)
                            guard vertex < 81 else { throw ResourceError.rejected("title_model_vertex_index") }
                            let pos = 297 + 12 * vertex
                            let local = SIMD2(Double(number(pos)) * scale.x + 640,
                                              Double(number(pos + 8)) * scale.z + offsetY)
                            let world = SIMD2<Double>(state.origin) + state.fractionalOrigin + local * state.scale
                            let depth = -Double(number(pos + 4)) * scale.y
                            let point = entering ? center + (world - center) * (1000 / max(1000 - depth, 10)) : world
                            guard abs(point.x) <= 32768, abs(point.y) <= 32768 else {
                                throw ResourceError.rejected("title_model_projected_vertex")
                            }
                            points.append(SIMD2<Float>(point))
                            uv.append(SIMD2(number(base + 24 + 4 * corner) * 1280,
                                            number(base + 40 + 4 * corner) * 720))
                        }
                        let raster = Type20Motion.Raster(pixels: pixels, vertices: points, opacity: state.opacity,
                            blend: .normal, multiplierRGB: 0xffffff, textureCoordinates: uv)
                        submissions.append(.init(childIndex: index, depth: Double(state.depth), draw: .particle(meshKey.offset, raster)))
                    }
                }
                return
            }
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
                submissions.append(.init(childIndex: index, depth: Double(childState.depth + Int64(leafDepth)),
                                         draw: .texture(leaf, childState, childData, [:])))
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
            if boundTextures[slot] != nil {
                let rootOrder = key.sampledRootDrawOrder ??
                    (key.sampledNestedDrawStateIsLiteral ? key.transform_fields?["0xa8"].map(Double.init) : nil)
                guard let rootDrawState, let depth = rootOrder else {
                    allParentKeysResolved = false
                    continue
                }
                guard nodes.count < 64, ordinaryCount < 64 else {
                    throw ResourceError.rejected("nested_motion_draw_limit")
                }
                let index = nodes.count
                nodes.append((nil, DirectNestedMotionSample(slot: slot, resource: container, action: selectedMember,
                    ticks: time, drawTypes: [key.type], parentDrawKeyOffset: key.offset)))
                ordinaryCount += 1
                submissions.append(.init(childIndex: index, depth: Double(rootDrawState.depth) + depth,
                                         draw: .texture(key, rootDrawState, data, boundTextures)))
                continue
            }
            if let child = slots[Int(slot)] {
                try expand(key, slot: slot, child: child, parent: nil, location: container, payload: data,
                           state: hostGeometrySupported && layer.opacity == 255 ? rootDrawState : nil,
                           nesting: 1)
                continue
            }
            let rootOrder = key.sampledRootDrawOrder ?? (key.sampledNestedDrawStateIsLiteral ? key.transform_fields?["0xa8"].map(Double.init) : nil)
            guard let rootDrawState, let depth = rootOrder else {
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
            submissions.append(.init(childIndex: index, depth: Double(rootDrawState.depth) + depth,
                                         draw: .texture(key, rootDrawState, data, boundTextures)))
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
            case .texture(let key, let state, let data, let boundTextures):
                do {
                    let covered = key.type == 10
                        ? try drawDirectNestedMask(key, data: data, state: state, textureCache: textureCache, canvas: &canvas)
                        : try drawFullTexturePreview(key, container: data, boundTextures: boundTextures,
                            origin: state.origin, hostScale: state.scale, layerOpacity: state.opacity,
                            inheritedSampling: state.sampling,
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
                                    state: DirectNestedDrawState, opacity: UInt8, childIndex: Int, viewportCenter: SIMD2<Float>,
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
                let vertex = pose.rotatedVertex((point - pivot) * pose.scale, centeredZ: 0)
                let local = SIMD2(vertex.x, vertex.y) + pose.translation
                let offset = SIMD2(instance.offset[0], instance.offset[1])
                let centeredZ = vertex.z * instance.scale + instance.offset[2] - input.volume[2] * 0.5
                let rotated = emitter.rotatedVertex(local * instance.scale + offset - emitterPivot, centeredZ: centeredZ)
                let parent = SIMD2(rotated.x, rotated.y) + emitter.translation
                let world = hostOrigin + parent * hostScale
                let translationZ = Float(key.transform_fields?["0x8c"] ?? 0)
                guard translationZ != 0 else { return world }
                let distance = max(1000 + translationZ - rotated.z, 10)
                return viewportCenter + (world - viewportCenter) * (1000 / distance)
            }
            guard points.allSatisfy({ (-32768...32767).contains($0.x) && (-32768...32767).contains($0.y) }) else {
                throw ResourceError.rejected("type20_projected_vertices_out_of_range")
            }
            // The raw depth mode is zero in this profile; 0x5823fc then
            // contributes zero, leaving the sum of the authored queue keys.
            let texture = Type20Motion.Raster(pixels: pixels, vertices: points,
                opacity: UInt8(Int(alpha) * Int(instance.opacity) / 255), blend: blend,
                multiplierRGB: multiplierRGB)
            draws.append(.init(childIndex: childIndex, depth: Double(state.depth + emitter.depth + pose.depth),
                               draw: .particle(key.offset, texture)))
            return .init(instance: instance, wrappedClock: time, activeKeyOffsets: offsets,
                         projectedQuad: points.map { [$0.x, $0.y] })
        }
        return (.init(trackOffset: key.offset, textureSlot: slot, resource: resource, randomTableSHA256: table.sha256,
                      usedStartupFallback: table.usedStartupFallback, samples: samples), draws, canProject)
    }
}
