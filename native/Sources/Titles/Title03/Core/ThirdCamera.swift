import Foundation
import CoreGraphics

// Desktop-only orthographic projection. Like the V11 drawing path, a
// front-facing camera keeps Z separate from the authored draw priority.
// The VM, checkpoint encoder and CLI continue to see the original pose.
extension ScriptMachine {
    /// A timed placement may outlive the current action. Read the original
    /// endpoints together so the translation, scale and roll share a phase.
    /// Never commit a presentation sample to the script or its checkpoints.
    package func desktopPlacement(_ handle: UInt64)
        -> (mode: UInt8, position: SIMD2<Float>, scale: SIMD2<Float>, roll: Double, elapsed: Int32, duration: Int32)? {
        guard nativeCommandProfile == .title03,
              let image = storage.images[handle], let origin = image.placement, origin.count == 3,
              storage.visualAnchorNames[handle] == nil,
              let motion = storage.placementTransitions[handle],
              motion.destination.count == 3, origin[2] == motion.destination[2],
              (1...60_000).contains(motion.duration), (0...motion.duration).contains(motion.elapsed),
              let end = motion.destinationTransform else { return nil }
        let start = image.transform ?? .identity
        func planar(_ value: ScriptStorage.ImageTransform) -> Bool {
            guard value.loop == 0, value.rotation.count == 3,
                  value.rotation[0] == 0, value.rotation[1] == 0 else { return false }
            return value.scale.count == 3 && value.scale[2] == 100
        }
        guard planar(start), planar(end) else { return nil }
        let mode = motion.savedMode ?? image.motion?.mode ?? image.savedPlacementMode ?? 1
        let strength = image.motion?.strength ?? image.savedPlacementStrength ?? 100
        guard (0...1000).contains(strength) else { return nil }
        let t = motion.quantizedProgress
        let weight: Double?
        switch mode {
        case 0:
            weight = motion.elapsed == motion.duration ? 1 : 0
        case 1, 3, 7:
            weight = nil  // Use the same rounding and phase as the V5 sampler.
        case 4:
            weight = pow(t, 1 + 1.4 * Double(strength) / 100)
        case 8:
            let a = pow(2 * min(t, 1-t), 1 + 1.4 * Double(strength) / 100) / 2
            weight = t < 0.5 ? a : 1-a
        case 17, 18:
            // The supplied move table names outback and inback. Their
            // overshoot coefficient is a host approximation, as for camera motion.
            let a = mode == 17 ? 1-t : t
            let overshoot = 1.70158 * Double(strength) / 100
            let b = a * a * ((overshoot + 1) * a - overshoot)
            weight = mode == 17 ? 1-b : b
        default: return nil
        }
        func axis(_ from: Int32, _ to: Int32) -> Float {
            if let weight { return Float(Double(from) + (Double(to) - Double(from)) * weight) }
            return motion.sampleAxis(from: from, to: to, mode: mode, strength: strength)
        }
        let position = SIMD2(axis(origin[0], motion.destination[0]), axis(origin[1], motion.destination[1]))
        let scale = SIMD2(axis(start.scale[0], end.scale[0]), axis(start.scale[1], end.scale[1]))
        guard abs(position.x) <= 32_768, abs(position.y) <= 32_768,
              abs(scale.x) <= 6400, (0...6400).contains(scale.y) else { return nil }
        let roll = Double(axis(start.rotation[2], end.rotation[2]))
        guard roll.isFinite else { return nil }
        return (mode, position, scale, roll, motion.elapsed, motion.duration)
    }

    package func desktopPlane() -> (view: ScriptMachine, transforms: [UInt64: CGAffineTransform],
                                    depth: Float?, objects: Int, rolls: [UInt64: Double])? {
        guard nativeCommandProfile == .title03, let range = storage.cameraPriorities,
              range.lower <= range.upper else { return nil }
        let easing = storage.cameraEasingState
        var pose = easing.current
        // The third title's 500 ms opening move uses a nonlinear depth
        // curve. The unknown Z value has no contribution to screen X/Y
        // when all other axes are constant. Never invent a sampled Z.
        let depthOnly = easing.selector == 2 && easing.duration == 500 &&
            (0..<easing.duration).contains(easing.elapsed) &&
            easing.start == ScriptStorage.CameraEasingState.initialComponents && pose == easing.start &&
            easing.target == [0, 0, -100, 1, 1, 1, 0, 0, 0]
        // The other opening move is sampled mid-flight. V5 selector 2
        // shares the series ease-out curve used by V11. Apply the curve
        // to the view copy only, retaining the interpreter's raw state.
        let canInterpolate = [2, 5, 7, 10].contains(easing.selector) && easing.duration > 0 &&
            (0...easing.duration).contains(easing.elapsed) && easing.start.count == 9 &&
            easing.target.count == 9 && easing.start == pose && easing.strength.isFinite &&
            (0...100).contains(easing.strength)
        if !easing.currentIsKnown, canInterpolate, !depthOnly {
            let t = Float(easing.elapsed) / Float(easing.duration)
            let power = Float(1 + 1.4 * Double(easing.strength))
            let weight: Float
            switch easing.selector {
            case 2: weight = Float(1.0 - pow(1.0 - Double(t), Double(power)))
            case 7: weight = Float(pow(Double(t), Double(power)))
            case 5, 10:
                let x = easing.selector == 5 ? 1-t : t
                let over = Float(1.70158) * easing.strength
                let back = x*x*((over + 1)*x - over)
                weight = easing.selector == 5 ? 1-back : back
            default: return nil
            }
            pose = zip(easing.start, easing.target).map { a, b in
                Float(Double(a) + (Double(b) - Double(a)) * Double(weight))
            }
        }
        guard pose.count == 9, easing.currentIsKnown || depthOnly || canInterpolate,
              storage.cameraGeneratorFilterRequests.count == storage.cameraGeneratorFilterStates.count,
              storage.cameraGeneratorFilterStates.allSatisfy({ $0 != nil }) else { return nil }
        let generators = storage.cameraGeneratorRequests.values.sorted { $0.index < $1.index }
            + storage.cameraGeneratorFilterStates.compactMap { $0 }
        for generator in generators {
            let args = generator.arguments
            guard args.count == 8, (0...2).contains(args[6]) else { return nil }
            guard let value = generator.desktopSample(random: storage.nativeTGeneratorRandomTable),
                  value.count == 3 else { return nil }
            for i in 0..<3 { pose[3 * Int(args[6]) + i] += value[i] }
        }
        guard pose.allSatisfy({ $0.isFinite && abs($0) <= 16_777_216 }),
              (0.01...64).contains(pose[3]), (0.01...64).contains(pose[4]),
              pose[5] == 1, pose[6...] == [0, 0, 0] else { return nil }

        let sx = CGFloat(pose[3]), sy = CGFloat(pose[4])
        let affine = CGAffineTransform(a: sx, b: 0, c: 0, d: sy,
            tx: 640 - (640 + CGFloat(pose[0])) * sx, ty: 360 - (360 + CGFloat(pose[1])) * sy)
        let affected = range.lower...range.upper
        // Text is composed in screen space. Refuse to flatten a moving text
        // plane if a future script includes it in the world priority range.
        if !affine.isIdentity, storage.messages.values.contains(where: { message in
            guard message.enabled, let p = message.placement, p.count >= 3 else { return false }
            return affected.contains(p[2])
        }) { return nil }

        var flat = self
        flat.storage.cameraInitialized = false
        flat.storage.cameraPlacementRequest = nil
        flat.storage.cameraGeneratorRequests = [:]
        flat.storage.cameraGeneratorFilterRequests = []
        flat.storage.cameraGeneratorFilterStates = []
        flat.storage.cameraEasingState = .init()
        var depths = 0
        var rolls: [UInt64: Double] = [:]
        var localTransforms: [UInt64: CGAffineTransform] = [:]
        for (handle, image) in storage.images where image.isDrawable {
            let p = image.transform ?? .identity
            guard p.scale.count == 3, p.scale[2] == 100,
                  p.rotation.count == 3, p.rotation[0] == 0, p.rotation[1] == 0, p.loop == 0 else { continue }
            // Raster backgrounds may rotate AND zoom during a wait (k08_01).
            // The flat copy supplies an integral anchor. Project the residual
            // translation and exact scale before the parent camera. Retain
            // the script's signed roll, including sweeps larger than 180°.
            if let target = storage.placementTransitions[handle]?.destinationTransform,
               p.rotation != target.rotation || p.scale != target.scale || p.depth != target.depth,
               let path = image.resource?.sourceFile.lowercased(),
               path.hasSuffix(".png") || path.hasSuffix(".jpg") || path.hasSuffix(".jpeg"),
               let placement = image.placement, let sample = desktopPlacement(handle),
               sample.scale.x > 0, sample.scale.y > 0 {
                let x = Int32(sample.position.x.rounded(.toNearestOrEven))
                let y = Int32(sample.position.y.rounded(.toNearestOrEven))
                let scaleX = CGFloat(sample.scale.x) / 100
                let scaleY = CGFloat(sample.scale.y) / 100
                flat.storage.images[handle]?.placement = [x, y, placement[2]]
                flat.storage.images[handle]?.transform = .identity
                flat.storage.placementTransitions.removeValue(forKey: handle)
                localTransforms[handle] = CGAffineTransform(a: scaleX, b: 0, c: 0, d: scaleY,
                    tx: CGFloat(sample.position.x) - scaleX * CGFloat(x),
                    ty: CGFloat(sample.position.y) - scaleY * CGFloat(y))
                if sample.roll != 0 { rolls[handle] = sample.roll }
                if p.depth != 0 || target.depth != 0 { depths += 1 }
                continue
            }
            guard p.depth != 0 || p.rotation[2] != 0 else { continue }
            if let end = storage.placementTransitions[handle]?.destinationTransform,
               end.rotation != p.rotation || end.scale[2] != 100 { continue }
            if p.rotation[2] != 0 { rolls[handle] = Double(p.rotation[2] % 360) }
            // With no tilt the orthographic projection preserves the
            // screen plane. Rotate in the canvas around the script anchor.
            flat.storage.images[handle]?.transform = .init(depth: 0, scale: p.scale,
                                                          rotation: [0,0,0], loop: p.loop)
            if p.depth != 0 { depths += 1 }
        }
        var transforms: [UInt64: CGAffineTransform] = [:]
        if !affine.isIdentity {
            for layer in flat.staticImageLayers where affected.contains(layer.priority) {
                transforms[layer.id] = affine
            }
        }
        for (id, local) in localTransforms {
            transforms[id] = local.concatenating(transforms[id] ?? .identity)
        }
        for (id, image) in storage.images where image.isDrawable && !image.generatorRequests.isEmpty {
            var move = SIMD2<Float>.zero
            for g in image.generatorRequests.values.sorted(by: { $0.index < $1.index }) {
                guard g.arguments.count == 8, g.arguments[6] == 0,
                      let value = g.desktopSample(random: storage.nativeTGeneratorRandomTable), value.count == 3,
                      value[0].isFinite, value[1].isFinite else { continue }
                move += SIMD2(value[0], value[1])
            }
            if move != .zero, abs(move.x) < 32_768, abs(move.y) < 32_768 {
                let offset = CGAffineTransform(translationX: CGFloat(move.x), y: CGFloat(move.y))
                transforms[id] = offset.concatenating(transforms[id] ?? .identity)
            }
        }
        return (flat, transforms, depthOnly && !easing.currentIsKnown ? nil : pose[2], depths, rolls)
    }
}

extension ScriptMachine {
    /// Register visual clocks for the remaining position filters in the
    /// supplied scripts. Existing V5 generator records always win. Leave
    /// unknown descriptors unresolved so the primary sampler can flag them.
    package mutating func desktopStartCameraFilters() {
        guard nativeCommandProfile == .title03,
              storage.cameraGeneratorFilterStates.count == storage.cameraGeneratorFilterRequests.count else { return }
        for i in storage.cameraGeneratorFilterStates.indices where storage.cameraGeneratorFilterStates[i] == nil {
            let descriptor = storage.cameraGeneratorFilterRequests[i]
            guard let sampled = ScriptStorage.GeneratorRequest.desktopPosition(descriptor, index: i) else { continue }
            storage.cameraGeneratorFilterStates[i] = sampled
            if sampled.arguments.first == 1 { _ = storage.tGeneratorRandomTable() }
        }
    }

    package var desktopCameraDiagnostic: String {
        let items = (Array(storage.cameraGeneratorRequests.values) + storage.cameraGeneratorFilterStates.compactMap { $0 })
        let missing = storage.cameraGeneratorFilterStates.filter { $0 == nil }.count
        let codes = items.map { $0.arguments.map(String.init).joined(separator: ",") }.sorted().joined(separator: "|")
        let pose = storage.cameraEasingState.current.map { String($0) }.joined(separator: ",")
        let ease = storage.cameraEasingState
        return "unknown=\(missing) current=\(pose) mode=\(ease.selector) age=\(ease.elapsed) span=\(ease.duration) target=\(ease.target) generators=\(codes)"
    }
}

private extension ScriptStorage.GeneratorRequest {
    static func desktopPosition(_ descriptor: String, index: Int) -> Self? {
        guard descriptor.utf8.count < 512 else { return nil }
        var fields: [String: String] = [:]
        let known: Set<String> = ["mode", "cycle", "fade", "time", "infinity", "target", "delay", "x", "y", "z"]
        for item in descriptor.lowercased().split(separator: ",", omittingEmptySubsequences: false) {
            let pair = item.split(separator: ":", omittingEmptySubsequences: false)
            guard pair.count == 2, known.contains(String(pair[0])),
                  fields.updateValue(String(pair[1]), forKey: String(pair[0])) == nil else { return nil }
        }
        let modes: [String: Int32] = ["sin": 7, "abssin": 8, "random": 1]
        let fades: [String: Int32] = ["none": 0, "in": 1, "out": 2, "inout": 3]
        guard fields["target"] == "position", fields["infinity"] == "false",
              let mode = modes[fields["mode"] ?? ""], let fade = fades[fields["fade"] ?? ""],
              let cycle = Int32(fields["cycle"] ?? "100"), cycle > 0,
              let time = Int32(fields["time"] ?? ""), time > 0,
              let delay = Int32(fields["delay"] ?? "0"), delay >= 0,
              let x = Int32(fields["x"] ?? "0"), let y = Int32(fields["y"] ?? "0"),
              let z = Int32(fields["z"] ?? "0") else { return nil }
        return Self(index: Int32(index), arguments: [mode, time, cycle, x, y, z, 0, fade],
                    active: false, currentTime: 0, startOffset: delay)
    }

    // The script names the sine and absolute-sine forms explicitly. Use
    // the series' 1024-sample host waveform and V5 unit conversion. Exact
    // interpolation between Windows frames still needs a paired recording.
    func desktopSample(random: [UInt32]?) -> [Float]? {
        let a = arguments
        guard a.count == 8 else { return nil }
        if let nativeOutputValues { return nativeOutputValues }
        let zero: [Float] = [0, 0, 0]
        let elapsed = Int64(currentTime) - Int64(startOffset)
        if a[0] == 0 || elapsed < 0 || a[3...5].allSatisfy({ $0 == 0 }) { return zero }
        let length = Int64(nativeDuration)
        if !active && a[1] >= 0 && elapsed >= length { return zero }
        guard a[2] > 0 else { return nil }
        let t = Float(Double(min(elapsed, length)) / Double(length))
        let gain: Float
        if elapsed >= length { gain = 1 }
        else {
            switch a[7] {
            case 0: gain = 1
            case 1: gain = t
            case 2: gain = 1 - t
            case 3: gain = 2 * min(t, 1 - t)
            default: return nil
            }
        }
        let amplitude = nativeScaledValues.map { $0 * gain }
        if gain == 0 { return zero }
        let cycle = Int64(a[2])
        if a[0] == 1, let random, random.count == 1024 {
            let offsets: [Int64] = [0, 0x159, 0x238]
            return amplitude.enumerated().map { axis, size in
                let index = Int((elapsed / cycle + offsets[axis] + 0x111) & 1023)
                let fraction = Double(random[index] & 0x00ff_ffff) / 16_777_216
                return Float((2 * fraction - 1) * Double(size))
            }
        }
        let phase = Float(Double(elapsed % cycle) / Double(cycle))
        let wave: Float
        switch a[0] {
        case 3: wave = phase < 0.5 ? 1 : -1
        case 4: wave = phase < 0.5 ? 1 : 0
        case 5, 6:
            let p = phase > 0.75 ? phase - 0.75 : phase + 0.25
            let value = p < 0.5 ? 4 * p - 1 : 3 - 4 * p
            wave = a[0] == 5 ? value : abs(value)
        case 7, 8:
            let angle = Float(Double(phase) * 2 * 3.14159265)
            let idx = Int(Double(angle) * 512 * 0.3183098865475128) & 1023
            let value = Float(sin(Double(idx) * (2 * 3.14159265 / 1024)))
            wave = a[0] == 7 ? value : abs(value)
        default: return nil
        }
        return amplitude.map { $0 * wave }
    }
}

extension ScriptMachine.StaticImageLayer {
    /// The V5 sampler includes the nearest integral camera translation in
    /// (x,y). The game canvas is pixel-aligned. Never consume unknown 3D
    /// transforms, rotation or scale as a translation.
    package var requiresThirdTransform: Bool {
        unappliedTransform && unappliedTransformReasons != ["camera_unresolved:fractional_camera_translation"]
    }
}
