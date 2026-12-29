import Foundation
import CoreGraphics

// Desktop-only orthographic projection. Like the V11 drawing path, a
// front-facing camera keeps Z separate from the authored draw priority.
// The VM, checkpoint encoder and CLI continue to see the original pose.
extension ScriptMachine {
    package func desktopPlane() -> (view: ScriptMachine, transforms: [UInt64: CGAffineTransform],
                                    depth: Float?, objects: Int)? {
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
        guard pose.count == 9, easing.currentIsKnown || depthOnly,
              storage.cameraGeneratorFilterRequests.count == storage.cameraGeneratorFilterStates.count,
              storage.cameraGeneratorFilterStates.allSatisfy({ $0 != nil }) else { return nil }
        let generators = storage.cameraGeneratorRequests.values.sorted { $0.index < $1.index }
            + storage.cameraGeneratorFilterStates.compactMap { $0 }
        for generator in generators {
            let args = generator.arguments
            guard args.count == 8, (0...2).contains(args[6]) else { return nil }
            if let value = generator.nativeOutputValues {
                guard value.count == 3 else { return nil }
                for i in 0..<3 { pose[3 * Int(args[6]) + i] += value[i] }
            } else if args[0] != 0 {
                let age = Int64(generator.currentTime) - Int64(generator.startOffset)
                guard !generator.active, args[1] >= 0, age >= Int64(generator.nativeDuration) else { return nil }
            }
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
        for (handle, image) in storage.images where image.isDrawable {
            guard let p = image.transform, p.depth != 0, p.scale.count == 3,
                  p.scale[2] == 100, p.rotation == [0, 0, 0], p.loop == 0 else { continue }
            if let end = storage.placementTransitions[handle]?.destinationTransform,
               end.rotation != p.rotation || end.scale[2] != 100 { continue }
            // For this orthographic matrix the coefficients multiplying
            // object Z in both X and Y are exactly zero, and W stays one.
            flat.storage.images[handle]?.transform = .init(depth: 0, scale: p.scale,
                                                          rotation: p.rotation, loop: p.loop)
            depths += 1
        }
        var transforms: [UInt64: CGAffineTransform] = [:]
        if !affine.isIdentity {
            for layer in flat.staticImageLayers where affected.contains(layer.priority) {
                transforms[layer.id] = affine
            }
        }
        return (flat, transforms, easing.currentIsKnown ? pose[2] : nil, depths)
    }
}
