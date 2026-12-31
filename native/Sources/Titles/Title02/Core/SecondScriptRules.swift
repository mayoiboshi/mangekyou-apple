import Foundation

extension SecondTitleProfile {
    // Seven GBK font names occur in the otherwise CP932 configuration.
    // Retain the original byte coordinates, including padding after NUL.
    static let patchedFontEncoding = "cp932+gbk-fonts"

    static func configEncoding(path: String, digest: String) -> String? {
        path == "GameData/System/config.txt" && digest == configSHA256 ? patchedFontEncoding : nil
    }

    static func consumeFont(_ bytes: [UInt8], offset: inout Int, into output: inout [ScriptScalar]) -> Bool {
        guard bytes[offset...].starts(with: [0xba, 0xda, 0xcc, 0xe5]) else { return false }
        output.append(ScriptScalar(value: "黑", bytes: offset..<(offset + 2)))
        output.append(ScriptScalar(value: "体", bytes: (offset + 2)..<(offset + 4)))
        offset += 4
        if offset < bytes.count, bytes[offset] == 0 {
            while offset < bytes.count, bytes[offset] != 13, bytes[offset] != 10 { offset += 1 }
        }
        return true
    }

    // Inferred for the two ?skp checks in this custom callback. Keep a
    // bare bang invalid in the general parser.
    static func condition(_ raw: String, command: String, site: ScriptLocation) -> String {
        guard command == "if", raw == "ResultInt[0]==!",
              site.sourceFile.hasSuffix("/avg/imoscripter_custom.s") else { return raw }
        return "ResultInt[0]==1"
    }
}

extension ScriptExpression {
    /// ExtraMode and character results may compare a string with an integer.
    /// Apply this fallback after the common operators have had precedence.
    static func secondComparison(_ lhs: ScriptValue, _ op: String, _ rhs: ScriptValue) -> ScriptValue? {
        guard op == "==" || op == "!=" else { return nil }
        switch (lhs, rhs) {
        case (.integer(let number), .string(let text)), (.string(let text), .integer(let number)):
            let equal = integerTextCache(text).map { $0 == number } ?? (text == String(number))
            return .integer((op == "==" ? equal : !equal) ? 1 : 0)
        default:
            return nil
        }
    }
}

extension ScriptStorage {
    /// The native reset walks the existing result arrays in place: strings
    /// become empty, integers zero and object slots null (TValueArrayString
    /// `0x69e310`, TValueArrayInteger `0x69e134`, reached through `0x6c1be4`
    /// → `0x6caee8` → virtual slot 0). The binding and its element count stay,
    /// so reading an existing slot after a clear yields the default value
    /// rather than an unbound-name error.
    mutating func clearSecondResultSlots() {
        for (name, replacement) in [
            ("resultstr", ScriptValue.string("")),
            ("resultint", .integer(0)),
            ("resultobj", .object(Self.nullHandle)),
        ] {
            let key = Data(name.utf8)
            guard let binding = global[key] else { continue }
            global[key] = ScriptBinding(elements: binding.elements.map { _ in replacement })
        }
    }
}
