import AppKit
import Foundation
import MangekyouCore

/// The same player handles the four input sequences. A route never installs
/// a checkpoint, mutates story flags, or uses a different script catalog.
struct FifthRoute: Sendable {
    let name: String
    let stage: String
    let choices: [Int32]
    let slot: Int
    var section: Bool { stage == "section" }
    var scout: Bool { stage == "scout" || section }
    var cold: Bool { stage == "cold" }
    var manualPage: String? {
        switch stage {
        case "options": return "option"
        case "files": return "file"
        default: return nil
        }
    }
    var route: Bool { stage == "strict" || stage == "scout" }
    static let selected: Self? = {
        let env = ProcessInfo.processInfo.environment
        let args = Array(CommandLine.arguments.dropFirst())
        guard args == ["--verify-title05-route"] || (!FifthLocalLaunch.isBundled &&
            args.contains(where: { $0 == "--replay-route" || $0 == "--replay-route-realtime" ||
                $0 == "--check-title-quit=yes" || $0.hasPrefix("--check-experimental-save-adoption=") })),
              let name = env["MANGEKYOU_ROUTE_NAME"], let stage = env["MANGEKYOU_ROUTE_STAGE"],
              let input = ["K":"11111111110", "R":"111110", "M":"1100", "KR":"00"][name],
              ["scout", "strict", "cold", "compare", "options", "files", "section"].contains(stage) else { return nil }
        return Self(name: name, stage: stage, choices: input.map { $0 == "1" ? 1 : 0 },
                    slot: Int(env["MANGEKYOU_ROUTE_WINDOW"] ?? "0") ?? 0)
    }()

    func arguments(for settings: FifthLocalLaunch) throws -> [String] {
        guard let path = ProcessInfo.processInfo.environment["MANGEKYOU_ROUTE_SLOTS"] else {
            throw ResourceError.rejected("fifth_route_missing_scratch")
        }
        let target = try SafeDirectory(URL(fileURLWithPath: path, isDirectory: true))
        let root = URL(fileURLWithPath: settings.assets).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let parts = target.root.pathComponents
        guard parts.starts(with: root.pathComponents), root.lastPathComponent == "research",
              parts.count == root.pathComponents.count + 3, parts.last == "slots",
              parts[parts.count - 3].range(of: #"^r[0-9]{3,5}[a-z]?$"#, options: .regularExpression) != nil,
              target.root.path != settings.saves else { throw ResourceError.rejected("fifth_route_scratch_scope") }
        let names = try target.entries().map(\.name).sorted()
        let argument: String
        if stage == "compare" || section {
            guard let n = ProcessInfo.processInfo.environment["MANGEKYOU_ROUTE_COMPARE"],
                  let index = Int(n), (0...119).contains(index), names.contains("SaveData\(index).svd") else {
                throw ResourceError.rejected("fifth_route_compare_snapshot")
            }
            argument = "--check-experimental-save-adoption=SaveData\(index).svd"
        } else {
            guard names == (cold ? ["SystemData.dat"] : []) else {
                throw ResourceError.rejected("fifth_route_initial_inventory")
            }
            argument = cold || manualPage != nil ? "--check-title-quit=yes" : (scout ? "--replay-route" : "--replay-route-realtime")
        }
        return ["--save-dir", path, argument]
    }

    static func record(_ event: String, _ values: [String: Any] = [:]) {
        guard selected != nil else { return }
        var row = values
        row["event"] = event
        row["timeNS"] = DispatchTime.now().uptimeNanoseconds
        if let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys,.withoutEscapingSlashes]) {
            var output = Data("fifth_event=".utf8)
            output.append(data)
            output.append(10)
            FileHandle.standardError.write(output)
        } else { FileHandle.standardError.write(Data("fifth_event_encoding_failed=1\n".utf8)) }
    }

    func title(_ machine: ScriptMachine, stage: String) throws {
        guard machine.canStartFromTitle, let site = machine.playbackStatus.currentLocation else {
            throw ResourceError.rejected("fifth_route_title_missing")
        }
        var flags: [String: Int32] = [:]
        for key in ["#g_clearflag","#k_clearflag","#kr_clearflag","#m_clearflag","#r_clearflag","#spopenflag"] {
            if let value = try? machine.value(named: key).integer { flags[key] = value }
        }
        Self.record("title", ["stage": stage,"source": site.sourceFile,"line": site.lineNumber,
            "fileSHA": site.sourceSHA256, "flags": flags, "step": machine.playbackStatus.steps,
            "history": machine.labelHistoryStorageShape,
            "extra": machine.titleButtons.keys.contains { machine.titleButtonTarget($0) == "@@!extra" }])
        if stage == "returned" {
            let summary = machine.summary
            let encoder = JSONEncoder()
            var metadata: [String: Any] = [:]
            metadata["visits"] = try JSONSerialization.jsonObject(with: encoder.encode(summary.sourceVisits ?? []))
            metadata["coverage"] = try JSONSerialization.jsonObject(with: encoder.encode(summary.sourceCoverage?.entries ?? []))
            metadata["visitsTruncated"] = summary.sourceVisitsTruncated ?? true
            metadata["coverageTruncated"] = summary.sourceCoverage?.truncated ?? true
            Self.record("coverage", metadata)
        }
    }
}

@MainActor
enum FifthRouteActivity {
    private static var activity: NSObjectProtocol?
    static func begin() {
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Fifth title local graphics and audio verification")
    }
}
