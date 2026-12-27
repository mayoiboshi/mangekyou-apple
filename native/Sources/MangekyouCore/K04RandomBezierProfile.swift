import Foundation

/// K04's standalone image uses an infinite position generator. The native
/// generator parses the cycle and axis amplitudes separately. Keep the
/// remaining fields explicit and validate the table and image separately.
package enum K04RandomBezierProfile {
    package static let sourceSHA256 = "e2ac340bb66ecdb1b99842cd676f79d58daaefc6d30f56a5cdb37b73525449ae"
    package static func supports(_ descriptor: String) -> Bool {
        let fields = descriptor.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 10, fields[0] == "mode:randombezier",
              fields[2] == "fade:out", fields[3] == "time:0", fields[4] == "delay:0",
              fields[5] == "infinity:true", fields[6] == "target:position", fields[9] == "z:0" else {
            return false
        }
        func number(_ field: Substring, prefix: String) -> Int32? {
            guard field.hasPrefix(prefix) else { return nil }
            let text = field.dropFirst(prefix.count)
            guard let value = Int32(text), String(value) == text else { return nil }
            return value
        }
        guard let cycle = number(fields[1], prefix: "cycle:"),
              let x = number(fields[7], prefix: "x:"), let y = number(fields[8], prefix: "y:") else { return false }
        return (1...0x0fff_ffff).contains(cycle) && (0...32767).contains(x) && (0...32767).contains(y)
    }
    package static func matches(source: ScriptLocation?, member: Int32?, bindings: [Int32: ScriptLocation],
                                descriptors: [String]) -> Bool {
        descriptors.count == 1 && supports(descriptors[0]) &&
            matchesStandaloneSource(source, member: member, bindings: bindings)
    }
    package static func matchesStandaloneSource(_ source: ScriptLocation?, member: Int32?,
                                                bindings: [Int32: ScriptLocation]) -> Bool {
        guard let source, source.byteOffset == 0, source.sourceSHA256 == sourceSHA256,
              source.rangeSHA256 == sourceSHA256, member == 0, bindings.isEmpty else { return false }
        return true
    }
}
