import Foundation

extension ScriptRecord {
    func parseInteger(to candidate: inout ScriptStorage) throws -> String {
        try arity(2)
        func conversionOperand(_ slot: Int) throws -> ScriptValue {
            try readOperand(slot, in: candidate, rejectingMutation: "mutating_integer_conversion_operand")
        }
        guard case .string(let text) = try conversionOperand(0),
              let fallback = try conversionOperand(1).integer else {
            throw ResourceError.rejected("integer_conversion_requires_string_and_default")
        }
        // 0x6aff0f passes the text and integer default to the conversion helper.
        candidate.clearResultBindings()
        try candidate.resultInteger(ScriptExpression.integerTextCache(text) ?? fallback)
        return "string_integer_default_candidate"
    }

    func setTextPrefix(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(1)
        guard entryScope == [ScriptStorage.replacementHandle] else {
            throw ResourceError.rejected("reader_prefix_requires_replacement_scope")
        }
        let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_reader_prefix_operand")
        guard case .string(let prefix) = value, prefix.utf8.count <= 8192,
              !prefix.unicodeScalars.contains(where: { $0.value < 32 }) else {
            throw ResourceError.rejected("reader_prefix_outside_profile")
        }
        if command == "et" {
            candidate.exceptTextPrefix = prefix
        } else {
            candidate.noWordLineText = prefix
        }
        return "reader_prefix_\(command)_candidate"
    }

    func substitutePattern(to candidate: inout ScriptStorage) throws -> String {
        let action: String
        let output: String
        let thirdTitleSource = self.location.sourceFile == "data7.pack/avg/include_route.s" &&
            self.location.sourceSHA256 == "d1f03256401919b550e745fd47f164b1c3143a54bce83a6d8b6a14065c16b47c" &&
            self.location.lineNumber == 336
            || self.location.sourceFile == "data7.pack/misc/misc.s" &&
            self.location.sourceSHA256 == "743b2854ac257f2bf66f68b59d618fd35d79a18521fff25c12deb4fbaf514784" &&
            [297, 299, 301].contains(self.location.lineNumber)
        if self.fields.count == 2, thirdTitleSource {
            // The pinned third-title helpers use four exact two-operand sed forms.
            output = try ScriptRegexSubstitution.replaceThirdTitleSed(
                input: callLabel(1, in: candidate), expression: callLabel(0, in: candidate))
        } else {
            try arity(3)
            output = try ScriptRegexSubstitution.replace(input: callLabel(0, in: candidate),
                pattern: callLabel(1, in: candidate), with: callLabel(2, in: candidate))
        }
        candidate.clearResultBindings()
        try candidate.resultString(output)
        action = thirdTitleSource ? "third_title_regex_substitution_candidate"
                                  : "bounded_regex_substitution_candidate"
        return action
    }

    func convertCharacters(to candidate: inout ScriptStorage) throws -> String {
        try arity(1)
        let input = try callLabel(0, in: candidate)
        let output = try ScriptCharacterConversion.zenc(input)
        candidate.clearResultBindings()
        try candidate.resultString(output)
        return "zenc_empty_input_candidate"
    }

    func replaceOrSplit(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let action: String
        let numericDivide = command == "div" && self.fields.count == 5
        if !numericDivide, command != "rep" || self.fields.count != 3 { try arity(2) }
        func stringOperand(_ slot: Int) throws -> String {
            let value = try readOperand(slot, in: candidate, rejectingMutation: "mutating_string_operand_outside_profile")
            guard case .string(let string) = value else {
                throw ResourceError.rejected("string_command_requires_strings")
            }
            return string
        }
        if command == "div" {
            let delimiter = try stringOperand(0), input = try stringOperand(1)
            guard [",", ":", ";", "＠"].contains(delimiter), let separator = delimiter.first,
                  !input.contains("\r"), !input.contains("\n") else {
                throw ResourceError.rejected("divide_delimiter_or_quoting_outside_profile")
            }
            if numericDivide {
                guard try field(2) == "1", try field(3) == "1", try field(4) == "0" else {
                    throw ResourceError.rejected("divide_options_outside_profile")
                }
            }
            let fields = ScriptStringList.splitUnquoted(input, separator: separator, stripSpacing: numericDivide)
            guard fields.count <= 16 else {
                throw ResourceError.rejected("divide_field_limit")
            }
            candidate.clearResultBindings()
            // TScriptRoutineResult declares sixteen string slots.
            let values = fields.map { ScriptValue.string(String($0)) }
            try candidate.setConfigResultArray(values + Array(repeating: .string(""),count: 16-values.count),string: true)
            if numericDivide {
                // 0x6b0e24 converts each field with the supplied integer fallback.
                let numbers = fields.map { ScriptValue.integer(ScriptExpression.integerTextCache(String($0)) ?? 0) }
                try candidate.setConfigResultArray(numbers + Array(repeating: .integer(0),count: 16-numbers.count),string: false)
            } else {
                try candidate.resultInteger(Int32(fields.count))
            }
            switch separator {
            case ":": action = "colon_divide_candidate"
            case ";": action = "semicolon_divide_candidate"
            case "＠": action = "fullwidth_at_divide_candidate"
            default: action = numericDivide ? "comma_divide_numeric_candidate" : "comma_divide_candidate"
            }
            return action
        }
        let input = try stringOperand(0), needle = try stringOperand(1)
        let replacement: String
        if self.fields.count == 3 {
            let value = try readOperand(2, in: candidate, rejectingMutation: "mutating_string_operand_outside_profile")
            switch value {
            case .string(let text): replacement = text
            case .integer(let integer): replacement = String(integer)
            case .object: throw ResourceError.rejected("string_command_requires_strings")
            }
        } else { replacement = "" }
        let output = needle.isEmpty && self.fields.count == 2 ? input :
            try scriptLiteralReplace(input, needle: needle, replacement: replacement)
        candidate.clearResultBindings()
        try candidate.resultString(output)
        action = "literal_replace_candidate"
        return action
    }

    func transformFileName(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(command == "cfe" ? 2 : 1)
        guard entryScope == [ScriptStorage.miscHandle] else {
            throw ResourceError.rejected("filename_operation_requires_misc_scope")
        }
        let path = try callLabel(0, in: candidate)
        let result: String
        if command == "efn" {
            // 0x6c4821 calls the filename extraction helper.
            result = String(path.split(whereSeparator: { $0 == "/" || $0 == "\\" || $0 == ":" }).last ?? "")
        } else if command == "efe" {
            // 0x6c486d calls 0x416610, which searches backwards
            // among dot, backslash and colon and returns from a dot.
            if let boundary = path.lastIndex(where: { $0 == "." || $0 == "\\" || $0 == ":" }),
               path[boundary] == "." {
                result = String(path[boundary...])
            } else {
                result = ""
            }
        } else {
            // 0x6c493b calls the extension replacement helper.
            let suffix = try callLabel(1, in: candidate)
            let boundary = path.lastIndex(where: { $0 == "/" || $0 == "\\" || $0 == ":" })
            if let dot = path.lastIndex(of: "."), boundary.map({ dot > $0 }) ?? true {
                result = String(path[..<dot]) + suffix
            } else {
                result = path + suffix
            }
        }
        candidate.clearResultBindings()
        try candidate.resultString(result)
        return "misc_filename_\(command)_candidate"
    }

    func replaceTableKeys(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(1)
        guard entryScope.count == 1,
              let handle = entryScope.first,
              let table = candidate.tables[handle] else {
            throw ResourceError.rejected("table_replacement_requires_single_scope")
        }
        // 0x6ce356 evaluates the operand before clearing results
        // and assigning ResultStr[0], which can itself be the operand.
        let result = try table.replacingLiteralKeys(in: callLabel(0, in: candidate))
        candidate.clearResultBindings()
        try candidate.resultString(result)
        return "table_literal_replacement_candidate"
    }

    func replaceRegisteredKeys(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(1)
        guard entryScope == [ScriptStorage.replacementHandle] else {
            throw ResourceError.rejected("replacement_query_requires_scope")
        }
        var text = try callLabel(0, in: candidate)
        // 0x696a8c copies its input before applying registered rules.
        for key in candidate.replacementOrder {
            guard let rule = candidate.replacementRules[key] else { continue }
            text = try scriptLiteralReplace(text, needle: rule.key, replacement: rule.value)
        }
        candidate.clearResultBindings()
        try candidate.resultString(text)
        return "registered_literal_replacement_candidate"
    }

    func trimString(to candidate: inout ScriptStorage) throws -> String {
        try arity(1)
        let text = try callLabel(0, in: candidate)
        // 0x414ef4 trims UTF-16 units through U+0020 at both ends.
        let scalars = text.unicodeScalars
        let start = scalars.firstIndex(where: { $0.value > 0x20 })
        let end = scalars.lastIndex(where: { $0.value > 0x20 })
        let trimmed = if let start, let end { String(scalars[start...end]) } else { "" }
        candidate.clearResultBindings()
        try candidate.resultString(trimmed)
        return "trim_string_candidate"
    }

    func stringLength(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let action: String
        let legacyJapanese = candidate.configuration?.summary?.source.sourceSHA256
            == ScriptTable.thirdTitleConfigurationSHA256
        guard command != "len" || legacyJapanese else {
            throw ResourceError.rejected("unsupported_command")
        }
        try arity(command == "len" ? 1 : 3)
        func copyOperand(_ slot: Int) throws -> ScriptValue {
            try readOperand(slot, in: candidate, rejectingMutation: "mutating_string_copy_operand")
        }
        guard case .string(let text) = try copyOperand(0), text.utf8.count <= 8192 else {
            throw ResourceError.rejected("string_copy_operand_outside_profile")
        }
        if command == "len" {
            // Title 3's 0x4847cc advances across each CP932 lead/trail pair
            // and increments the character count once.
            let count = try legacyJapaneseCharacters(text).count
            candidate.clearResultBindings()
            try candidate.resultInteger(Int32(count))
            action = "legacy_string_length_candidate"
            return action
        }
        guard let start = try copyOperand(1).integer, start > 0,
              let count = try copyOperand(2).integer, count >= 0 else {
            throw ResourceError.rejected("string_copy_operand_outside_profile")
        }
        if legacyJapanese {
            // The same lead-byte scan in title 3's 0x484814 makes
            // copy positions and lengths one-based character counts.
            let characters = try legacyJapaneseCharacters(text)
            let begin = characters.index(characters.startIndex, offsetBy: Int(start) - 1,
                                         limitedBy: characters.endIndex) ?? characters.endIndex
            let end = characters.index(begin, offsetBy: Int(count),
                                       limitedBy: characters.endIndex) ?? characters.endIndex
            candidate.clearResultBindings()
            try candidate.resultString(String(characters[begin..<end]))
            action = "legacy_string_copy_candidate"
            return action
        }
        // The script uses one-based positions. Preserve UTF-16 indexing
        // and stop if a range cuts a surrogate pair.
        let units = Array(text.utf16)
        let offset = min(units.count, Int(start) - 1)
        let end = min(units.count, offset + Int(count))
        let slice = units[offset..<end]
        let result = String(decoding: slice, as: UTF16.self)
        guard result.utf16.elementsEqual(slice) else {
            throw ResourceError.rejected("string_copy_partial_scalar")
        }
        candidate.clearResultBindings()
        try candidate.resultString(result)
        action = "string_copy_candidate"
        return action
    }

    func findString(to candidate: inout ScriptStorage) throws -> String {
        try arity(2)
        let strings: [String] = try self.fields.indices.map { slot in
            let value = try readOperand(slot, in: candidate, rejectingMutation: "mutating_position_operand")
            guard case .string(let text) = value, text.utf8.count <= 8192 else {
                throw ResourceError.rejected("position_requires_bounded_string")
            }
            return asciiLower(text)
        }
        // 0x6af748 calls the UTF-16 substring search; the result is one-based.
        let match = (strings[1] as NSString).range(of: strings[0], options: .literal)
        candidate.clearResultBindings()
        try candidate.resultInteger(strings[0].isEmpty || match.location == NSNotFound ? 0 : Int32(match.location + 1))
        return "string_position_candidate"
    }

    func lookupLastTableMatch(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(1)
        guard entryScope.count == 1,
              let handle = entryScope.first,
              let table = candidate.tables[handle] else {
            throw ResourceError.rejected("table_position_requires_single_table")
        }
        let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_table_position_operand")
        guard case .string(let text) = value else {
            throw ResourceError.rejected("table_position_requires_string")
        }
        // 0x563c79 initializes -1, then scans table names in reverse.
        let match = try table.lastLiteralMatch(in: text)
        candidate.clearResultBindings()
        try candidate.setConfigResultArray([.integer(match?.index ?? -1),
            .integer(match.flatMap { ScriptExpression.integerTextCache($0.value) } ?? 0)],string: false)
        try candidate.setConfigResultArray([.string(match?.name ?? ""),.string(match?.value ?? "")],string: true)
        return "table_reverse_position_candidate"
    }

    func formatString(to candidate: inout ScriptStorage) throws -> String {
        let action: String
        guard (2...32).contains(self.fields.count), self.fields.count % 2 == 0 else {
            throw ResourceError.rejected("format_requires_bounded_pairs")
        }
        var formatted = ""
        for i in stride(from: 0,to: self.fields.count,by: 2) {
            func readOperand(_ slot: Int) throws -> ScriptValue {
                try self.readOperand(slot, in: candidate, rejectingMutation: "mutating_format_operand_outside_profile")
            }
            guard case .string(let format) = try readOperand(i) else { throw ResourceError.rejected("format_requires_string") }
            formatted += try ScriptFormat.pair(format,readOperand(i+1))
            guard formatted.utf8.count <= 8192 else { throw ResourceError.rejected("format_output_limit") }
        }
        try candidate.resultString(formatted); action = "format_pairs_candidate"
        return action
    }
}
