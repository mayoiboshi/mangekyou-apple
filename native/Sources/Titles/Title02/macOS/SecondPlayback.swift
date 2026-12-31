import AppKit
import Foundation
import MangekyouCore
import SwiftUI

struct SecondPulse: Sendable {
    let count: Int
    let caption: String
}

/// View state is per window. The interpreter and audio clocks stay on
/// PlayerSession's executor, including when an idle timer defers a request.
struct SecondPlayback {
    enum Control {
        case history, forward(Bool), stopAuto
    }

    /// The title's ViewScroll timer fires once per frame. A user action
    /// must survive that short callback, but cannot outlive its session.
    enum TitleAction {
        case start, language(PlayerLanguage)

        var label: String {
            switch self {
            case .start: "start"
            case .language(let language): language.rawValue
            }
        }
    }

    // While a line is changing the native script can temporarily hide
    // SysButton. Keep the stop shortcut available throughout that handoff.
    static func handlesAutoStop(_ event: NSEvent) -> Bool {
        event.charactersIgnoringModifiers?.lowercased() == "a"
            && event.modifierFlags.intersection([.shift, .control, .option, .command]) == [.command, .shift]
    }

    var pendingTitle: TitleAction?
    var deferred: Control?
    var pending: Bool?
    private(set) var advancing = false
    var stopRequested = false
    var progress = SecondPulse(count: 0, caption: "")
    var unread: UUID?

    mutating func begin() {
        unread = nil
        advancing = true
        stopRequested = false
        progress = SecondPulse(count: 0, caption: "")
    }

    mutating func end() {
        advancing = false
        stopRequested = false
        progress = SecondPulse(count: 0, caption: "")
    }
}

extension PlayerState {
    var canStopSecondAuto: Bool {
        second && dialogueAutoActive && !isSystemLoadFrame && !isWaitingForLoadConfirmation && !isTerminal
    }

    var allowsSecondTitleAction: Bool {
        second && canStartFromTitle && status.phase == .waitingForEvent && !isSystemLoadFrame
            && !isWaitingForLoadConfirmation && !isTerminal
    }
}

/// Drive the live machine up to a UI sample or a hard boundary. The caller
/// owns rollback and can yield to the main actor between samples.
struct SecondForwardRun {
    enum Step {
        case preview(SecondPulse)
        case reached(SecondForward.Boundary)
    }

    private var forward: SecondForward
    private let readOnly: Bool
    private let limit: Int? = {
        guard SecondLocalLaunch.checking else { return nil }
        switch SecondLocalLaunch.checkMode {
        case "interrupt", "skip-save": return 17
        case "letterbox": return 407
        default: return nil
        }
    }()
    private let start = ContinuousClock.now
    private var nextPreview = ContinuousClock.now
    private var last = -1
    private var stop = false

    init(
        machine: inout ScriptMachine, assets: SafeDirectory, readOnly: Bool,
        positions: [UInt64: Double]
    ) throws {
        self.readOnly = readOnly
        forward = try SecondForward(machine: &machine, directory: assets, onlyRead: readOnly, positions: positions)
    }

    mutating func next(_ machine: inout ScriptMachine, saves: SafeDirectory) throws -> Step {
        while true {
            try Task.checkCancellation()
            if let limit, forward.messages >= limit { stop = true }
            guard let boundary = try forward.advance(&machine, stop: stop, preview: .now >= nextPreview) else {
                continue
            }
            if boundary == .sample {
                guard last != forward.messages else {
                    didPresent(stop: false)
                    continue
                }
                last = forward.messages
                return .preview(SecondPulse(count: last, caption: machine.visibleStoryDialogueBody ?? ""))
            }
            try forward.handoff(&machine)
            if !forward.readKeys.isEmpty {
                let keys = try ObservedDialogueReadHistory.recordBatch(forward.readKeys, in: saves)
                machine.mergeObservedDialogueReadHistory(keys)
            }
            if SecondLocalLaunch.checking { report(boundary) }
            return .reached(boundary)
        }
    }

    mutating func didPresent(stop requested: Bool) {
        stop = stop || requested
        nextPreview = .now.advanced(by: .milliseconds(110))
    }

    private func report(_ boundary: SecondForward.Boundary) {
        let seconds = start.duration(to: .now) / .seconds(1)
        let visits = forward.visits.compactMap { source -> String? in
            let file = String(source.split(separator: "/").last ?? "")
            return file.hasPrefix("w17_") ? file : nil
        }.sorted().joined(separator: ",")
        let line =
            "second_fast stop=\(boundary.rawValue) readOnly=\(readOnly) messages=\(forward.messages)"
            + " steps=\(forward.commands) sources=\(forward.visits.count) finals=\(visits)"
            + " movies=\(forward.movies.joined(separator: ",")) starts=\(forward.starts)"
            + " transitions=\(forward.transitions) time=\(seconds)"
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    static func reportFailure(_ error: Error, machine: ScriptMachine) {
        guard SecondLocalLaunch.checking else { return }
        let state = machine.playbackStatus
        let line =
            "second_fast_failure steps=\(state.steps) issue=\(error)"
            + " source=\(state.currentLocation?.sourceFile ?? "-") line=\(state.currentLocation?.lineNumber ?? 0)"
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }
}

struct SecondForwardView: View {
    let playback: SecondPlayback
    let stop: () -> Void

    var body: some View {
        if playback.advancing {
            ZStack {
                Color.black.opacity(0.48).contentShape(Rectangle()).onTapGesture { stop() }
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Image(systemName: "forward.fill").foregroundStyle(.cyan)
                        Text(playback.stopRequested ? "正在停止…" : "快进中").font(.headline)
                        Spacer(minLength: 24)
                        Text("已推进 \(playback.progress.count) 句").monospacedDigit().foregroundStyle(.secondary)
                        Button("停止", action: stop).keyboardShortcut(.cancelAction)
                    }
                    Text(playback.progress.caption).lineLimit(2).font(.system(size: 17)).frame(
                        maxWidth: .infinity, minHeight: 50, alignment: .leading)
                }
                .padding(20).frame(maxWidth: 590)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16)).padding()
            }
        } else if playback.unread != nil {
            Text("已到未读内容").padding(.vertical, 10).padding(.horizontal, 18)
                .background(.regularMaterial, in: Capsule()).allowsHitTesting(false)
        }
    }
}
