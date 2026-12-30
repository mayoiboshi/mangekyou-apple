import Foundation

extension ScriptMachine {
    /// Expose only the desktop sentence transitions for which the game
    /// supplied a prior scene, layer boundary and explicit visual clock.
    package struct DesktopTransition: Sendable {
        package let priority: Int32
        package let duration: Int32
        package let elapsed: Int32
        package let rule: ScriptLocation?
        package let strength: UInt32
        package let mosaic: Bool
    }

    package func desktopTransition() throws -> DesktopTransition? {
        guard nativeCommandProfile == .title03, savedCaptureIsBound,
              let duration = storage.fadeInDuration, duration > 0,
              let start = storage.fadeInStartTick else { return nil }
        let elapsed = storage.visualTicks - start
        guard elapsed >= 0, elapsed < Int64(duration) else { return nil }
        guard let priority = storage.effectCapturePriority, storage.fadeInPriority == priority,
              storage.fadeInAnimation == nil, let mode = storage.fadeInMode, mode == 0 || mode == 4,
              storage.fadeTransform == [0, 0, 100, 100, 0],
              storage.fadeTiming?.mode == 1, storage.fadeTiming?.power == 100 else {
            throw ResourceError.rejected("third_scene_transition_profile")
        }
        let strength = storage.fadeInRule?.power ?? 0
        guard (0...255).contains(strength) else { throw ResourceError.rejected("third_scene_mask_strength") }
        return DesktopTransition(priority: priority, duration: duration, elapsed: Int32(elapsed),
                                 rule: storage.fadeInRule?.resource, strength: UInt32(strength), mosaic: mode == 4)
    }
}
