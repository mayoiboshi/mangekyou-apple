import Foundation

extension ScriptMachine {
    /// Frozen script inputs. These are plain value snapshots, not pointers
    /// into the live storage and not a second copy of the interpreter.
    package struct FirstSceneCapture: Sendable {
        package enum Source: Sendable { case title, story }
        package let source: Source
        package let priority: Int32
        package let layers: [StaticImageLayer]
        package let step: Int
    }

    package struct FirstSceneFade: Sendable {
        package enum Style: Sendable, Equatable {
            case overlap
            case rule(ScriptLocation, power: Int32)
            case animation(ScriptLocation)
        }

        package let style: Style
        package let priority: Int32
        package let duration: Int32
        package let elapsed: Int32

        package var progress: Double {
            duration > 0 ? min(1, max(0, Double(elapsed) / Double(duration))) : 1
        }

        package var outgoingOpacity: UInt8 {
            UInt8(clamping: Int(((1 - progress) * 255).rounded()))
        }
    }

    /// Stop *after* the committed capture, before an image or character is
    /// replaced. Only the first game's title and AVG script own this path.
    package mutating func runFirstSceneSlice() throws -> FirstSceneCapture? {
        guard usesFirstTitleWindow, !liveDialogueSkipIsActive else {
            try run()
            return nil
        }
        guard let site = try runSlice(stepQuota: 10_000, stopAtCapture: true),
              let priority = storage.effectCapturePriority else { return nil }
        let kind: FirstSceneCapture.Source
        switch site.sourceSHA256 {
        case FirstTitleProfile.titleScript: kind = .title
        case FirstTitleProfile.fadeScript: kind = .story
        default: return nil
        }
        return FirstSceneCapture(source: kind, priority: priority,
            layers: firstTitleDisplayLayers.filter { $0.priority <= priority }, step: playbackStatus.steps)
    }

    /// Read the evaluated eff.fdi request including parameters inherited
    /// from AVG tables. An empty capture or a zero duration is a cut.
    package func firstSceneFade(for capture: FirstSceneCapture) -> FirstSceneFade? {
        guard !liveDialogueSkipIsActive, storage.effectCapturePriority == capture.priority,
              storage.fadeInMode == 0, let start = storage.fadeInStartTick,
              let duration = storage.fadeInDuration, duration > 0 else { return nil }
        let z = storage.fadeInPriority ?? capture.priority
        let style: FirstSceneFade.Style
        if let animation = storage.fadeInAnimation {
            style = .animation(animation)
        } else if let rule = storage.fadeInRule {
            style = rule.resource.sourceFile.lowercased().hasSuffix(".b")
                ? .animation(rule.resource) : .rule(rule.resource, power: rule.power)
        } else {
            style = .overlap
        }
        return FirstSceneFade(style: style, priority: z, duration: duration,
                              elapsed: max(0, Int32(clamping: storage.visualTicks - start)))
    }
}
