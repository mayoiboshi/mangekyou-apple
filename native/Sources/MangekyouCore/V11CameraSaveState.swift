import Foundation

/// Fifth-title camera state sampled on the host visual clock. Generator modes
/// whose current output cannot be reconstructed are rejected at capture.
package struct V11CameraSaveState: Sendable {
    typealias Pose = SaveCameraMotion.Pose

    private static let identity = Pose(position: .zero, scale: SIMD3(repeating: 1), rotation: .zero)
    private var start: Pose? = Self.identity
    private var target = Self.identity
    private var duration: Int32 = 0
    private var loop: Int32 = 0
    private var placementTick: Int64 = 0
    private var initialTick: Int64 = 0
    private var curve: UInt8 = 0
    private var strength: Float = 1
    private var colorStart: (rgb: Int32, alpha: Int32)? = (0, 0)
    private var colorTarget: (rgb: Int32, alpha: Int32) = (0, 0)
    private var colorDuration: Int32 = 0
    private var colorLoop: Int32 = 0
    private var colorTick: Int64 = 0
    private var generators: [Int32: Generator] = [:]
    private var filter = ""
    private var filterTick: Int64 = 0
    private var restoredFilterGenerators: [Generator]?
    private var restoredPose: (value: Pose, tick: Int64)?
    private var restoredClockIssue: String?

    package struct RenderSample: Encodable, Sendable {
        package let forward: [Float]
        package let lowerPriority: Int32
        package let upperPriority: Int32
        package let textureFilter: UInt8
        package let colorRGB: Int32
        package let colorAlpha: Int32
        package let blendMode: Int32
        package let elapsed: Int32
        package let duration: Int32
    }

    struct Restore {
        let camera: V11CameraSaveState
        let priorities: (lower: Int32, upper: Int32)
        let movement: (mode: Int32, strength: Int32)
        let textureFilter: UInt8
        let blend: Int32
    }

    static func restore(_ engine: SaveEngineState, in bytes: Data, at tick: Int64) throws -> Restore {
        guard let motion = engine.cameraMotion, motion.duration >= 0, motion.elapsed >= 0,
              motion.elapsed <= motion.duration, motion.curve <= 15 else {
            throw ResourceError.rejected("save_v11_restored_camera_motion")
        }
        let raw = try engine.v11CameraData(in: bytes)
        // The wrapper, controller and transform have fixed sizes in the V11
        // profile emitted by 0x6a7b78/0x6a6620/0x6a62ec.
        let generatorStart = 53 + 4 + 121 + 168
        guard raw.count >= generatorStart + 4 * 56 + 2 + 40,
              word(raw, at: 0) == 10, raw[4..<36].allSatisfy({ $0 == 0 }),
              word(raw, at: 53) == 3, word(raw, at: 53 + 4 + 121) == 1 else {
            throw ResourceError.rejected("save_v11_restored_camera_layout")
        }
        var reader = generatorStart
        func nextGenerator() throws -> Generator {
            guard raw.count - reader >= 56 else { throw ResourceError.rejected("save_v11_restored_camera_bounds") }
            defer { reader += 56 }
            return try Generator(record: raw.subdata(in: reader..<(reader + 56)), tick: tick)
        }
        var camera = V11CameraSaveState()
        camera.initialTick = tick
        for index in 0..<Int32(4) { camera.generators[index] = try nextGenerator() }

        let units = raw.withUnsafeBytes { Int(Int16(littleEndian: $0.loadUnaligned(fromByteOffset: reader, as: Int16.self))) }
        reader += 2
        guard units >= 0, units <= 8192, raw.count - reader >= units * 2 + 40,
              let filter = String(data: raw[reader..<(reader + units * 2)], encoding: .utf16LittleEndian) else {
            throw ResourceError.rejected("save_v11_restored_camera_filter")
        }
        reader += units * 2
        camera.filter = filter
        camera.filterTick = tick
        var group: [Generator] = []
        if !filter.isEmpty {
            for _ in filter.split(separator: "\\", omittingEmptySubsequences: false) {
                group.append(try nextGenerator())
            }
        }
        camera.restoredFilterGenerators = group

        guard raw.count - reader == 40, word(raw, at: reader + 8) == 2 else {
            throw ResourceError.rejected("save_v11_restored_camera_color_layout")
        }
        let colorDuration = word(raw, at: reader + 12)
        let colorElapsed = word(raw, at: reader + 16)
        let startRGB = word(raw, at: reader + 20), targetRGB = word(raw, at: reader + 24)
        let startAlpha = word(raw, at: reader + 28), targetAlpha = word(raw, at: reader + 32)
        guard colorDuration >= 0, colorElapsed >= 0, colorElapsed <= colorDuration,
              (0...0x00ff_ffff).contains(startRGB), (0...0x00ff_ffff).contains(targetRGB),
              (0...255).contains(startAlpha), (0...255).contains(targetAlpha) else {
            throw ResourceError.rejected("save_v11_restored_camera_color_clock")
        }
        camera.start = motion.start
        camera.target = motion.target
        camera.duration = motion.duration
        camera.loop = word(raw, at: reader)
        camera.placementTick = tick - Int64(motion.elapsed)
        camera.restoredPose = (motion.current, tick)
        camera.curve = motion.curve
        camera.strength = motion.strength
        camera.colorDuration = colorDuration
        camera.colorTick = tick - Int64(colorElapsed)
        camera.colorStart = (startRGB, startAlpha)
        camera.colorTarget = (targetRGB, targetAlpha)
        camera.colorLoop = word(raw, at: reader + 36)
        return Restore(camera: camera,
                       priorities: (word(raw, at: 36), word(raw, at: 40)),
                       movement: (word(raw, at: 44), word(raw, at: 48)),
                       textureFilter: raw[52], blend: word(raw, at: reader + 4))
    }

    mutating func reset(at tick: Int64) {
        self = Self()
        initialTick = tick
    }

    mutating func invalidateRestoredClock(_ error: Error) {
        restoredClockIssue = String(describing: error)
    }

    mutating func place(_ request: ScriptStorage.CameraPlacementRequest, mode: Int32,
                        strength: Int32, at tick: Int64) {
        let position = SIMD3(Float(request.position[0]), Float(request.position[1]), Float(request.position[2]))
        let scale = request.scale.map { Float(Double(max(1, $0)) * 0.01) }
        let rotation = request.rotation.map { Float(Double($0) / 360) }
        let next = Pose(position: position, scale: SIMD3(scale[0], scale[1], scale[2]),
                        rotation: SIMD3(rotation[0], rotation[1], rotation[2]))
        let previous = pose(at: tick)
        // 0x6a7884 maps script movement names to serialized curve indices.
        let curves: [Int32: UInt8] = [0: 0, 1: 1, 3: 2, 4: 7, 7: 3, 8: 8, 12: 12, 13: 13, 14: 14,
                                     15: 4, 16: 9, 17: 5, 18: 10, 19: 6, 20: 11]
        curve = curves[mode] ?? 1
        self.strength = Float(Double(strength) * 0.01)
        let span = max(0, request.duration)
        if request.loop >= -1 { loop = request.loop }
        if request.loop != 0 || duration != span || target != next {
            start = span == 0 ? next : previous
            target = next
            duration = span
            placementTick = tick
            restoredPose = nil
        }
    }

    mutating func color(alpha: Int32, rgb: Int32, duration: Int32, loop: Int32, at tick: Int64) {
        let previous = colorAt(tick)
        colorTarget = (rgb & 0x00ff_ffff, min(255, max(0, alpha)))
        colorDuration = max(0, duration)
        if loop >= -1 { colorLoop = loop }
        colorStart = colorDuration == 0 ? colorTarget : previous
        colorTick = tick
    }

    mutating func setGenerator(_ request: ScriptStorage.GeneratorRequest, at tick: Int64) {
        // 0x6a7d78 passes the script g operands to 0x5c9a80.
        generators[request.index] = Generator(
            mode: request.arguments[0], duration: request.arguments[1], cycle: request.arguments[2],
            amplitude: SIMD3(Float(request.arguments[3]), Float(request.arguments[4]), Float(request.arguments[5])),
            target: request.arguments[6], fade: request.arguments[7], infinite: request.persistent,
            delay: 0, tick: tick)
    }

    mutating func setFilter(_ descriptor: String, reset: Bool, at tick: Int64) {
        if descriptor != filter || reset {
            filter = descriptor
            filterTick = tick
            restoredFilterGenerators = nil
        }
    }

    /// The final camera object in the V11 engine tail, from 0x6a7b78.
    func encoded(at tick: Int64, priorities: (lower: Int32, upper: Int32)?,
                 movement: (mode: Int32, strength: Int32)?, textureFilter: UInt8,
                 blend: Int32?, usesDefaultRandomTable: Bool = false) throws -> Data {
        if let restoredClockIssue {
            throw ResourceError.rejected("save_v11_restored_camera_clock_unsupported:\(restoredClockIssue)")
        }
        guard loop == 0, colorLoop == 0, let start, let current = pose(at: tick),
              let colorStart else { throw ResourceError.rejected("save_v11_camera_transition_unsupported") }
        var data = Data()
        append(Int32(10), to: &data)
        data.append(Data(repeating: 0, count: 32))
        for value in [priorities?.lower ?? -2000, priorities?.upper ?? 999,
                      movement?.mode ?? 1, movement?.strength ?? 100] { append(value, to: &data) }
        data.append(textureFilter)
        append(Int32(3), to: &data)
        for group in [
            [current.position, start.position, target.position],
            [current.scale, start.scale, target.scale],
            [current.rotation, start.rotation, target.rotation]
        ] {
            for axis in 0..<3 {
                for values in group { append(values[axis].bitPattern, to: &data) }
            }
        }
        append(elapsed(at: tick, from: placementTick, duration: duration), to: &data)
        append(duration, to: &data)
        data.append(curve)
        append(strength.bitPattern, to: &data)

        let sample = try sampleGenerators(at: tick, from: current, usesDefaultRandomTable: usesDefaultRandomTable)
        data.append(try Self.transformRecord(sample.pose))
        data.append(sample.records)
        append(loop, to: &data)
        append(blend ?? 0, to: &data)
        append(Int32(2), to: &data)
        append(colorDuration, to: &data)
        append(elapsed(at: tick, from: colorTick, duration: colorDuration), to: &data)
        for word in [colorStart.rgb, colorTarget.rgb, colorStart.alpha, colorTarget.alpha, colorLoop] {
            append(word, to: &data)
        }
        return data
    }

    func renderSample(at tick: Int64, priorities: (lower: Int32, upper: Int32)?,
                      textureFilter: UInt8, blend: Int32?, usesDefaultRandomTable: Bool = false) throws -> RenderSample? {
        if let restoredClockIssue {
            throw ResourceError.rejected("save_v11_restored_camera_clock_unsupported:\(restoredClockIssue)")
        }
        guard let current = pose(at: tick), let color = colorAt(tick) else {
            throw ResourceError.rejected("scene_v11_camera_transition_unsupported")
        }
        let sample = try sampleGenerators(at: tick, from: current, usesDefaultRandomTable: usesDefaultRandomTable)
        let matrices = try Self.transformMatrices(sample.pose)
        let forward = matrices.forward
        let plane = [forward[0], forward[1], forward[4], forward[5], forward[12], forward[13]]
        guard plane != [1, 0, 0, 1, 0, 0] || textureFilter != 0 || color.alpha > 0 else { return nil }
        return .init(forward: plane, lowerPriority: priorities?.lower ?? -2000,
            upperPriority: priorities?.upper ?? 999, textureFilter: textureFilter,
            colorRGB: color.rgb, colorAlpha: color.alpha, blendMode: blend ?? 0,
            elapsed: elapsed(at: tick, from: placementTick, duration: duration), duration: duration)
    }

    private func sampleGenerators(at tick: Int64, from current: Pose, usesDefaultRandomTable: Bool) throws -> (pose: Pose, records: Data) {
        var effective = current
        var records = Data()
        for index in 0..<Int32(4) {
            let generator = generators[index] ?? Generator(tick: initialTick)
            records.append(try generator.encoded(at: tick, addingTo: &effective, usesDefaultRandomTable: usesDefaultRandomTable))
        }
        let group = try restoredFilterGenerators ?? parseGroup()
        guard let units = Int16(exactly: filter.utf16.count) else {
            throw ResourceError.rejected("save_v11_camera_filter_length")
        }
        append(units, to: &records)
        for unit in filter.utf16 { append(unit, to: &records) }
        for generator in group {
            records.append(try generator.encoded(at: tick, addingTo: &effective, usesDefaultRandomTable: usesDefaultRandomTable))
        }
        return (effective, records)
    }

    private func pose(at tick: Int64) -> Pose? {
        if let restoredPose, restoredPose.tick == tick { return restoredPose.value }
        if duration == 0 { return target }
        guard let start, loop == 0 else { return nil }
        let progress = Float(elapsed(at: tick, from: placementTick, duration: duration)) / Float(duration)
        if progress >= 1 { return target }
        if progress <= 0 || curve == 0 || start == target { return start }
        let position: Float
        switch curve {
        case 1: position = progress
        case 2: position = Float(1.0 - pow(1.0 - Double(progress), Double(Float(1 + 1.4 * Double(strength)))))
        default: return nil
        }
        return .init(position: Self.interpolate(start.position, target.position, position),
                     scale: Self.interpolate(start.scale, target.scale, position),
                     rotation: Self.interpolate(start.rotation, target.rotation, position))
    }

    private static func interpolate(_ start: SIMD3<Float>, _ end: SIMD3<Float>, _ progress: Float) -> SIMD3<Float> {
        let result = SIMD3<Double>(start) + (SIMD3<Double>(end) - SIMD3<Double>(start)) * Double(progress)
        return SIMD3<Float>(result)
    }

    private func colorAt(_ tick: Int64) -> (rgb: Int32, alpha: Int32)? {
        if colorDuration < 2 { return colorTarget }
        guard let colorStart, colorLoop == 0 else { return nil }
        let progress = Int32(Int64(elapsed(at: tick, from: colorTick, duration: colorDuration)) * 256 / Int64(colorDuration))
        func interpolate(_ begin: Int32, _ end: Int32) -> Int32 {
            ((256 - progress) * begin + progress * end) / 256
        }
        var rgb: Int32 = 0
        for shift in [0, 8, 16] {
            rgb |= interpolate((colorStart.rgb >> shift) & 255, (colorTarget.rgb >> shift) & 255) << shift
        }
        return (rgb, interpolate(colorStart.alpha, colorTarget.alpha))
    }

    private func elapsed(at tick: Int64, from began: Int64, duration: Int32) -> Int32 {
        Int32(min(Int64(duration), max(0, tick - began)))
    }

    private static func transformMatrices(_ pose: Pose) throws -> (forward: [Float], inverse: [Float]) {
        // 0x6a5e4c/0x6a5fa8 compose the camera's row-vector matrices around
        // the 1280x720 center. 0x4fc638 takes turns and stores sin/cos as Single.
        let sx = max(0.01, pose.scale.x), sy = max(0.01, pose.scale.y)
        let ix = Float(1.0 / Double(sx)), iy = Float(1.0 / Double(sy))
        let x = 640 + pose.position.x, y = 360 + pose.position.y
        let forward: [Float]
        let inverse: [Float]
        if pose.rotation.z == 0 {
            forward = [sx, 0, 0, 0, 0, sy, 0, 0, 0, 0, 1, 0,
                       640 - x * sx, 360 - y * sy, 0 - pose.position.z, 1]
            inverse = [ix, 0, 0, 0, 0, iy, 0, 0, 0, 0, 1, 0,
                       x - 640 * ix, y - 360 * iy, pose.position.z, 1]
        } else {
            let radians = Double(pose.rotation.z) * 2 * 3.14159265
            let cosine = Double(Float(cos(radians)))
            let sine = Double(Float(sin(radians)))
            func rotate(_ u: Float, _ v: Float, sine: Double) -> SIMD2<Float> {
                SIMD2(Float(Double(u) * cosine - Double(v) * sine),
                      Float(Double(u) * sine + Double(v) * cosine))
            }
            let fx = rotate(sx, 0, sine: -sine)
            let fy = rotate(0, sy, sine: -sine)
            let origin = rotate(-x * sx, -y * sy, sine: -sine)
            forward = [fx.x, fx.y, 0, 0, fy.x, fy.y, 0, 0, 0, 0, 1, 0,
                       origin.x + 640, origin.y + 360, 0 - pose.position.z, 1]

            let reciprocal = SIMD2(ix, iy)
            let rx = rotate(1, 0, sine: sine) * reciprocal
            let ry = rotate(0, 1, sine: sine) * reciprocal
            let inverseOrigin = rotate(-640, -360, sine: sine) * reciprocal
            inverse = [rx.x, rx.y, 0, 0, ry.x, ry.y, 0, 0, 0, 0, 1, 0,
                       inverseOrigin.x + x, inverseOrigin.y + y, pose.position.z, 1]
        }
        guard (forward + inverse).allSatisfy(\.isFinite) else {
            throw ResourceError.rejected("save_v11_camera_transform_nonfinite")
        }
        return (forward, inverse)
    }

    private static func transformRecord(_ pose: Pose) throws -> Data {
        let matrices = try transformMatrices(pose)
        var record = Data()
        append(Int32(1), to: &record)
        for vector in [pose.position, pose.scale, pose.rotation] {
            for axis in 0..<3 { append(vector[axis].bitPattern, to: &record) }
        }
        for value in matrices.forward + matrices.inverse { append(value.bitPattern, to: &record) }
        return record
    }

    private func parseGroup() throws -> [Generator] {
        guard !filter.isEmpty else { return [] }
        return try filter.split(separator: "\\", omittingEmptySubsequences: false).map {
            try Generator(descriptor: $0, tick: filterTick)
        }
    }

    private static let quake =
        "mode:random,cycle:25,fade:out,time:500,infinity:false,target:position,x:10,y:10,z:0"

    // The observed image g2 descriptor uses the same single vgene group record
    // as the V11 camera. Keep the existing mode-only record's initial tick.
    static func imageFilterInitialClock(_ descriptor: String) -> UInt32? {
        if descriptor == "mode" || K04RandomBezierProfile.supports(descriptor) { return 1 }
        // K05, K07, K15 (quake_v) and K17 use these exact finite forms.
        // Keep the omitted delay and the explicit zero delay distinct.
        switch descriptor {
        case quake,
             "mode:abssin,cycle:500,fade:none,time:250,delay:0,infinity:false,target:position,x:5,y:0,z:0",
             "mode:sin,cycle:100,fade:out,time:400,infinity:false,target:position,x:0,y:4,z:0",
             "mode:sin,cycle:100,fade:out,time:400,infinity:false,target:position,x:0,y:10,z:0",
             "mode:abssin,cycle:1000,fade:none,time:500,delay:0,infinity:false,target:position,x:0,y:0,z:5":
            return 0
        case "mode:sin,cycle:2000,fade:none,delay:0,infinity:true,target:position,x:1,y:0,z:0":
            // The persistent K17 motion omits time. Generator.encoded starts
            // zero-duration groups at tick one and records a minimum length of one.
            return 1
        default: break
        }
        guard (87...88).contains(descriptor.utf16.count) else { return nil }
        // The K04 background and character fades use the same deterministic
        // position generator as K02/K20. Only the observed amplitude pairs
        // are admitted. Restore still checks the complete encoded record.
        let prefix = "mode:sin,cycle:100,fade:out,time:"
        let position = ",delay:0,infinity:false,target:position,"
        switch descriptor {
        case prefix + "400" + position + "x:1,y:0,z:0",
             prefix + "400" + position + "x:2,y:0,z:0",
             prefix + "400" + position + "x:10,y:0,z:0",
             prefix + "400" + position + "x:0,y:5,z:0",
             prefix + "800" + position + "x:10,y:0,z:0":
            return 0
        default:
            return nil
        }
    }

    static func imageFilterRecord(_ descriptor: String, clock: UInt32,
                                  usesDefaultRandomTable: Bool = false) throws -> Data {
        let random = descriptor == quake || K04RandomBezierProfile.supports(descriptor)
        guard clock <= 0x0fff_ffff, let initial = imageFilterInitialClock(descriptor),
              !random || usesDefaultRandomTable else {
            throw ResourceError.rejected("save_image_generator_group_state_unmapped")
        }
        if descriptor == "mode" {
            let request = ScriptStorage.GeneratorRequest(index: 0, arguments: [0, 0, 100, 0, 0, 0, 0, 0],
                                                         persistent: false, currentTime: clock)
            return try SaveVisualObjectEncoder.encodeGeneratorRecord(request, outputWords: [0, 0, 0])
        }
        guard clock >= initial else {
            throw ResourceError.rejected("save_image_generator_group_state_unmapped")
        }
        let generator = try Generator(descriptor: descriptor[...], tick: 0)
        var pose = identity
        return try generator.encoded(at: Int64(clock - initial), addingTo: &pose,
                                     usesDefaultRandomTable: usesDefaultRandomTable)
    }

    static func imageFilterPosition(_ descriptor: String, clock: UInt32,
                                    usesDefaultRandomTable: Bool) throws -> SIMD3<Float> {
        let record = try imageFilterRecord(descriptor, clock: clock, usesDefaultRandomTable: usesDefaultRandomTable)
        return SIMD3(Float(bitPattern: UInt32(bitPattern: word(record, at: 39))),
                     Float(bitPattern: UInt32(bitPattern: word(record, at: 43))),
                     Float(bitPattern: UInt32(bitPattern: word(record, at: 47))))
    }

    // 0x5d1594 adds the three outputs independently. The translation at
    // 0x4fc2c0 updates the Z column without changing X or Y. Verify the
    // sampled camera before reducing this to the compositor's affine plane.
    func depthPreservesImagePlane(at tick: Int64, usesDefaultRandomTable: Bool) -> Bool {
        guard restoredClockIssue == nil, let current = pose(at: tick),
              let sample = try? sampleGenerators(at: tick, from: current, usesDefaultRandomTable: usesDefaultRandomTable),
              sample.pose.rotation.x == 0, sample.pose.rotation.y == 0,
              let matrix = try? Self.transformMatrices(sample.pose).forward else { return false }
        return matrix[8] == 0 && matrix[9] == 0 && matrix[11] == 0 && matrix[15] == 1
    }

    private struct Generator: Sendable {
        var mode: Int32 = 0
        var duration: Int32 = 0
        var cycle: Int32 = 0
        var amplitude: SIMD3<Float> = .zero
        var target: Int32 = 0
        var fade: Int32 = 2
        var infinite = false
        var delay: Int32 = 0
        let tick: Int64
        private var restoredInputs: SIMD3<Float>?
        private var restoredSample: SIMD3<Float>?
        private var restoredTime: Int32?

        init(mode: Int32 = 0, duration: Int32 = 0, cycle: Int32 = 0,
             amplitude: SIMD3<Float> = .zero, target: Int32 = 0, fade: Int32 = 2,
             infinite: Bool = false, delay: Int32 = 0, tick: Int64) {
            self.mode = mode
            self.duration = duration
            self.cycle = cycle
            self.amplitude = amplitude
            self.target = target
            self.fade = fade
            self.infinite = infinite
            self.delay = delay
            self.tick = tick
        }

        init(record: Data, tick: Int64) throws {
            guard record.count == 56, record.prefix(8).elementsEqual("vgene\0\0\0".utf8),
                  word(record, at: 8) == 3, record[51] <= 1 else {
                throw ResourceError.rejected("save_v11_restored_camera_generator_layout")
            }
            func vector(at offset: Int) -> SIMD3<Float> {
                SIMD3(Float(bitPattern: UInt32(bitPattern: word(record, at: offset))),
                      Float(bitPattern: UInt32(bitPattern: word(record, at: offset + 4))),
                      Float(bitPattern: UInt32(bitPattern: word(record, at: offset + 8))))
            }
            let time = word(record, at: 15)
            let duration = word(record, at: 19)
            let inputs = vector(at: 27)
            let sample = vector(at: 39)
            guard (0...0x0fff_ffff).contains(time), duration >= 1,
                  (0..<3).allSatisfy({ inputs[$0].isFinite && sample[$0].isFinite }) else {
                throw ResourceError.rejected("save_v11_restored_camera_generator_state")
            }
            self.init(mode: Int32(record[12]), duration: duration, cycle: word(record, at: 23),
                      target: Int32(record[13]), fade: Int32(record[14]), infinite: record[51] == 1,
                      delay: word(record, at: 52), tick: tick)
            restoredInputs = inputs
            restoredSample = sample
            restoredTime = time
        }

        init(descriptor: Substring, tick: Int64) throws {
            self.init(cycle: 100, fade: 0, tick: tick)
            var fields: [Substring: Substring] = [:]
            for field in descriptor.split(separator: ",", omittingEmptySubsequences: false) {
                let pair = field.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2, !pair[0].isEmpty,
                      fields.updateValue(pair[1], forKey: pair[0]) == nil else {
                    throw ResourceError.rejected("save_v11_camera_filter_descriptor")
                }
            }
            let modes: [Substring: Int32] = ["none": 0, "random": 1, "absrandom": 2, "square": 3,
                "abssquare": 4, "triangle": 5, "abstriangle": 6, "sin": 7, "abssin": 8,
                "randomlinear": 9, "absrandomlinear": 10, "randombezier": 11, "absrandombezier": 12]
            let fades: [Substring: Int32] = ["none": 0, "in": 1, "out": 2, "inout": 3, "inlinear": 1,
                "outlinear": 2, "inoutlinear": 3, "outinlinear": 7, "inquart": 4, "outquart": 5,
                "inoutquart": 6, "outinquart": 8]
            let targets: [Substring: Int32] = ["position": 0, "zoom": 1, "size": 1, "rotate": 2]
            func number(_ name: Substring, _ fallback: Int32 = 0) throws -> Int32 {
                guard let value = fields.removeValue(forKey: name) else { return fallback }
                guard let parsed = Int32(value) else { throw ResourceError.rejected("save_v11_camera_filter_number") }
                return parsed
            }
            guard let mode = modes[fields.removeValue(forKey: "mode") ?? "none"],
                  let fade = fades[fields.removeValue(forKey: "fade") ?? "none"],
                  let target = targets[fields.removeValue(forKey: "target") ?? "position"] else {
                throw ResourceError.rejected("save_v11_camera_filter_mode")
            }
            self.mode = mode
            self.fade = fade
            self.target = target
            cycle = try number("cycle", 100)
            duration = try number("time")
            delay = try number("delay")
            let persistent = fields.removeValue(forKey: "infinity") ?? "false"
            guard persistent == "false" || persistent == "true" else {
                throw ResourceError.rejected("save_v11_camera_filter_infinity")
            }
            infinite = persistent == "true"
            amplitude = try SIMD3(Float(number("x")), Float(number("y")), Float(number("z")))
            guard fields.isEmpty else { throw ResourceError.rejected("save_v11_camera_filter_field") }
        }

        private func envelope(age: Int32, length: Int32, permanent: Bool) -> Float {
            if age >= length { return permanent ? 1 : 0 }
            let progress = Float(Double(age) / Double(length))
            func easeOut(_ position: Float) -> Float {
                Float(1 - pow(1 - Double(position), Double(Float(2.4))))
            }
            // 0x5ca31c selects the two half-cycle curves independently.
            switch fade {
            case 0: return 1
            case 1: return progress
            case 2: return 1 - progress
            case 3: return progress < 0.5 ? 2 * progress : 2 * (1 - progress)
            case 4: return easeOut(progress)
            case 5: return 1 - easeOut(progress)
            case 6: return progress < 0.5 ? easeOut(2 * progress) : easeOut(2 * (1 - progress))
            case 7: return abs(2 * progress - 1)
            default: return progress < 0.5 ? 1 - easeOut(2 * progress) : 1 - easeOut(2 * (1 - progress))
            }
        }

        // 0x708953 selects this seed when the external random table is absent.
        // 0x4fcbe0 fills 1024 words using the high product at 0x404a30.
        private static let randomWords: [UInt32] = {
            var seed: UInt32 = 0x3f1754e7
            return (0..<1024).map { _ in
                seed = seed &* 0x08088405 &+ 1
                return UInt32((UInt64(seed) * 0x7fffffff) >> 32)
            }
        }()

        private func randomOutput(age: Int32, amplitude: SIMD3<Float>) -> SIMD3<Float> {
            let segment = cycle > 0 ? age / cycle : age
            func axis(_ salt: Int32, _ input: Float) -> Float {
                let index = Int((segment &+ salt &+ 0x111) & 1023)
                let fraction = Double(Self.randomWords[index] & 0xffffff) / 16777215
                return Float(fraction * (2 * Double(input)) - Double(input))
            }
            return SIMD3(axis(0, amplitude.x), axis(0x159, amplitude.y), axis(0x238, amplitude.z))
        }

        // 0x5ca028 samples four centered table entries through 0x5c9b14.
        // 0x4fd0fc builds quarter-length tangents; 0x4fd220 evaluates
        // the cubic with Single stores at each indicated boundary.
        private func randomBezier(age: Int32, amplitude: SIMD3<Float>) -> SIMD3<Float> {
            let segment = cycle > 0 ? age / cycle : age
            let phase = cycle > 0 ? age % cycle : 0
            let t = cycle > 0 ? Float(Double(phase) / Double(cycle)) : 0
            let u = Float(1 - Double(t))
            func axis(_ salt: Int32, _ input: Float) -> Float {
                if input == 0 { return 0 }
                func point(_ index: Int32) -> Float {
                    let slot = Int((segment &+ index &+ salt &+ 0x111) & 1023)
                    let fraction = Double(Self.randomWords[slot] & 0xffffff) / 16777215
                    return Float(fraction * (2 * Double(input)) - Double(input))
                }
                let p0 = point(0), p1 = point(1), p2 = point(2), p3 = point(3)
                let s1 = Float(((Double(p1) - Double(p0)) + (Double(p2) - Double(p1))) * 0.25)
                let s2 = Float(((Double(p2) - Double(p3)) + (Double(p1) - Double(p2))) * 0.25)
                let c1 = Float(Double(p1) + Double(s1)), c2 = Float(Double(p2) + Double(s2))
                let a = Double(u), b = Double(t)
                return Float(a * a * a * Double(p1) + 3 * a * a * b * Double(c1) +
                             3 * a * b * b * Double(c2) + b * b * b * Double(p2))
            }
            return SIMD3(axis(0, amplitude.x), axis(0x159, amplitude.y), axis(0x238, amplitude.z))
        }

        private func waveform(age: Int32) throws -> Float {
            let phase = cycle >= 1 ? Float(Double(age % cycle) / Double(cycle)) : 0
            switch mode {
            case 3:
                return phase < 0.5 ? 1 : -1
            case 4:
                return phase < 0.5 ? 1 : 0
            case 5, 6:
                let shifted = phase + 0.25
                let p = shifted > 1 ? shifted - 1 : shifted
                let triangle = p < 0.5 ? 4 * p - 1 : 3 - 4 * p
                return mode == 6 ? abs(triangle) : triangle
            case 7, 8:
                // 0x5c9e40/0x5c9eb0 form a Single angle and 0x4fcd44
                // truncates it to a table index. 0x4fccc0 initializes the
                // 1024 Single entries with fsin(index * 3.14159265 / 512).
                let angle = Float(Double(phase) * 2 * 3.14159265)
                let index = Int(Double(angle) * 512 * 0.3183098865475128) & 1023
                let sine = Float(sin(Double(index) * (2 * 3.14159265 / 1024)))
                return mode == 8 ? abs(sine) : sine
            default:
                throw ResourceError.rejected("save_v11_active_camera_generator_unsupported:mode=\(mode):age=\(age):duration=\(max(1, duration))")
            }
        }

        func encoded(at current: Int64, addingTo pose: inout Pose, usesDefaultRandomTable: Bool) throws -> Data {
            guard (0...12).contains(mode), (0...8).contains(fade), (0...2).contains(target),
                  delay >= 0 else { throw ResourceError.rejected("save_v11_camera_generator_profile") }
            let initialTime = Int64(restoredTime ?? (duration <= 0 ? 1 : 0))
            let time = Int32(truncatingIfNeeded: (max(0, current - tick) + initialTime) & 0x0fff_ffff)
            let length = max(1, duration)
            let permanent = infinite || duration < 0
            let age = time - delay
            let unit: Double = target == 1 ? 0.01 : target == 2 ? 1.0 / 360 : 1
            let input = restoredInputs ?? SIMD3<Float>(SIMD3<Double>(amplitude) * unit)
            let output: SIMD3<Float>
            if current == tick, let restoredSample {
                output = restoredSample
            } else if age < 0 || mode == 0 || input == .zero {
                output = .zero
            } else {
                let fade = envelope(age: age, length: length, permanent: permanent)
                // 0x5c9654 rounds the faded amplitudes before evaluating the waveform.
                if Double(fade) < 0.00001 { output = .zero }
                else if mode == 1 && usesDefaultRandomTable { output = randomOutput(age: age, amplitude: input * fade) }
                else if mode == 11 && usesDefaultRandomTable && cycle > 0 {
                    output = randomBezier(age: age, amplitude: input * fade)
                } else { output = input * fade * (try waveform(age: age)) }
            }
            switch target {
            case 0: pose = .init(position: pose.position + output, scale: pose.scale, rotation: pose.rotation)
            case 1: pose = .init(position: pose.position, scale: pose.scale + output, rotation: pose.rotation)
            default: pose = .init(position: pose.position, scale: pose.scale, rotation: pose.rotation + output)
            }
            var data = Data("vgene\0\0\0".utf8)
            append(Int32(3), to: &data)
            data.append(contentsOf: [UInt8(mode), UInt8(target), UInt8(fade)])
            for word in [time, length, cycle] { append(word, to: &data) }
            for vector in [input, output] {
                for axis in 0..<3 { append(vector[axis].bitPattern, to: &data) }
            }
            data.append(permanent ? 1 : 0)
            append(delay, to: &data)
            return data
        }
    }
}

private func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
    withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
}

private func word(_ data: Data, at offset: Int) -> Int32 {
    data.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: Int32.self)) }
}
