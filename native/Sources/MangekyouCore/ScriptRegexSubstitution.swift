import Foundation

enum ScriptRegexSubstitution {
    private static let supportedPatterns: Set<String> = [
        #".*?\[([^\]]*?)\].*$"#,
        #"\[rb,([^,]+),[^,]+\]"#,
        #"\[pc,([^\]]+)\]"#,
        #"\[([^\]]*).*?\]"#
    ]

    /// Parsed BREGEXP `s<delim>pattern<delim>replacement<delim>flags` expression.
    /// The original `\bsub` branch in FUN_0052e948 passes operand 1 as this
    /// specification and operand 2 as the subject to FUN_0050b0c0, which calls
    /// BREGEXP BSubst (FUN_0050b788); the result is stored in ResultStr[0].
    struct SubstituteSpecification {
        let pattern: String
        let replacement: String
        let options: NSRegularExpression.Options
        let isGlobal: Bool
    }

    static func parseSubstituteSpecification(_ specification: String) throws -> SubstituteSpecification {
        let characters = Array(specification)
        guard characters.count >= 4, characters[0] == "s" else {
            throw ResourceError.rejected("regex_substitution_spec_outside_profile")
        }
        let delimiter = characters[1]
        guard delimiter != "\\" else {
            throw ResourceError.rejected("regex_substitution_spec_outside_profile")
        }
        var index = 2
        func readSection() throws -> String {
            var section = ""
            var closed = false
            while index < characters.count {
                let character = characters[index]
                if character == "\\" && index + 1 < characters.count {
                    section.append(character)
                    section.append(characters[index + 1])
                    index += 2
                    continue
                }
                if character == delimiter {
                    index += 1
                    closed = true
                    break
                }
                section.append(character)
                index += 1
            }
            guard closed else {
                throw ResourceError.rejected("regex_substitution_spec_unterminated")
            }
            return section
        }
        let pattern = try readSection()
        let replacement = try readSection()
        var options: NSRegularExpression.Options = []
        var isGlobal = false
        while index < characters.count {
            switch characters[index] {
            case "g": isGlobal = true
            case "i": options.insert(.caseInsensitive)
            case "m": options.insert(.anchorsMatchLines)
            case "s": options.insert(.dotMatchesLineSeparators)
            case "k": break // BREGEXP 0x4000: two-byte character mode (character-level matching here).
            default: throw ResourceError.rejected("regex_substitution_flag_outside_profile")
            }
            index += 1
        }
        return SubstituteSpecification(pattern: pattern, replacement: replacement,
                                       options: options, isGlobal: isGlobal)
    }

    static func substitute(specification: String, input: String) throws -> String {
        let parsed = try parseSubstituteSpecification(specification)
        guard input.utf8.count <= 8192, parsed.replacement.utf8.count <= 8192,
              supportedPatterns.contains(parsed.pattern) else {
            throw ResourceError.rejected("regex_substitution_pattern_outside_profile")
        }
        let expression: NSRegularExpression
        do {
            expression = try NSRegularExpression(pattern: parsed.pattern, options: parsed.options)
        } catch {
            throw ResourceError.rejected("regex_substitution_compile_failed")
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        let output: String
        if parsed.isGlobal {
            output = expression.stringByReplacingMatches(in: input, range: range,
                                                          withTemplate: parsed.replacement)
        } else if let match = expression.firstMatch(in: input, range: range) {
            let mutable = NSMutableString(string: input)
            expression.replaceMatches(in: mutable, range: match.range, withTemplate: parsed.replacement)
            output = mutable as String
        } else {
            output = input
        }
        guard output.utf8.count <= 8192 else {
            throw ResourceError.rejected("regex_substitution_output_limit")
        }
        return output
    }

    /// The save-menu text helper uses these literal replacement expressions.
    /// REA shows bsub performs repeated global matches with capture expansion;
    /// other patterns remain unsupported until their option semantics are mapped.
    static func replace(input: String, pattern: String, with replacement: String) throws -> String {
        guard input.utf8.count <= 8192, replacement.utf8.count <= 8192,
              supportedPatterns.contains(pattern) else {
            throw ResourceError.rejected("regex_substitution_pattern_outside_profile")
        }
        let expression: NSRegularExpression
        do {
            // The fixed handler passes option mask 0x11. Ignore case and
            // single-line matching are the bounded candidate for this path.
            expression = try NSRegularExpression(pattern: pattern,
                options: [.caseInsensitive, .dotMatchesLineSeparators])
        } catch {
            throw ResourceError.rejected("regex_substitution_compile_failed")
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        let output = expression.stringByReplacingMatches(in: input, range: range, withTemplate: replacement)
        guard output.utf8.count <= 8192 else {
            throw ResourceError.rejected("regex_substitution_output_limit")
        }
        return output
    }
}
