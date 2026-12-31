import Foundation

enum ScriptRegexSubstitution {
    private static let supportedPatterns: Set<String> = [
        #".*?\[([^\]]*?)\].*$"#,
        #"\[rb,([^,]+),[^,]+\]"#,
        #"\[pc,([^\]]+)\]"#,
        #"\[([^\]]*).*?\]"#,
        "[n]$",
        "＋$"
    ]

    /// Parse the first two titles' 2-argument BREGEXP form `s/<pattern>/<replacement>/<flags>`.
    static func replaceExpression(_ expression: String, input: String) throws -> String {
        guard expression.utf8.count <= 8192, expression.hasPrefix("s/") else {
            throw ResourceError.rejected("regex_substitution_pattern_outside_profile")
        }
        var parts: [String] = []
        var current = ""
        var escaped = false
        for ch in expression.dropFirst(2) {
            if escaped {
                current.append("\\")
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "/" && parts.count < 2 {
                parts.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if escaped { current.append("\\") }
        parts.append(current)
        guard parts.count == 3 else {
            throw ResourceError.rejected("regex_substitution_pattern_outside_profile")
        }
        let pattern = parts[0], replacement = parts[1], flags = parts[2]
        guard flags.allSatisfy({ ["g", "k", "i", "m"].contains($0) }) else {
            throw ResourceError.rejected("regex_substitution_flags_outside_profile")
        }
        return try replace(input: input, pattern: pattern, with: replacement,
                           global: flags.contains("g"),
                           caseInsensitive: flags.contains("i"))
    }

    /// The save-menu text helper uses these literal replacement expressions.
    /// REA shows bsub performs repeated global matches with capture expansion;
    /// other patterns remain unsupported until their option semantics are mapped.
    static func replace(input: String, pattern: String, with replacement: String,
                        global: Bool = true, caseInsensitive: Bool = true) throws -> String {
        guard input.utf8.count <= 8192, replacement.utf8.count <= 8192,
              supportedPatterns.contains(pattern) else {
            throw ResourceError.rejected("regex_substitution_pattern_outside_profile")
        }
        let expression: NSRegularExpression
        do {
            var options: NSRegularExpression.Options = [.dotMatchesLineSeparators]
            if caseInsensitive { options.insert(.caseInsensitive) }
            expression = try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            throw ResourceError.rejected("regex_substitution_compile_failed")
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        let output: String
        if global {
            output = expression.stringByReplacingMatches(in: input, range: range, withTemplate: replacement)
        } else if let match = expression.firstMatch(in: input, range: range) {
            output = expression.stringByReplacingMatches(in: input, range: match.range, withTemplate: replacement)
        } else {
            output = input
        }
        guard output.utf8.count <= 8192 else {
            throw ResourceError.rejected("regex_substitution_output_limit")
        }
        return output
    }
}
