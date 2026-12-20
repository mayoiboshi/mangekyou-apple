import Foundation

/// Deliberately bounded candidate for the observed one-argument formatting calls.
enum ScriptFormat {
    static func pair(_ format: String, _ value: ScriptValue) throws -> String {
        guard format.utf8.count <= 8192 else { throw ResourceError.rejected("format_source_limit") }
        let chars = Array(format.unicodeScalars)
        var output = String.UnicodeScalarView(), index = 0, consumed = false
        func decimalDigits() throws -> Int? {
            let start = index
            var digits = 0
            while index < chars.count, (48...57).contains(chars[index].value) {
                digits = digits * 10 + Int(chars[index].value - 48)
                guard digits <= 8192 else { throw ResourceError.rejected("format_output_limit") }
                index += 1
            }
            return index > start ? digits : nil
        }
        while index < chars.count {
            if chars[index] != "%" { output.append(chars[index]); index += 1; continue }
            index += 1
            guard index < chars.count else { throw ResourceError.rejected("format_missing_specifier") }
            let width = try decimalDigits()
            var precision: Int?
            if index < chars.count, chars[index] == "." {
                index += 1
                precision = try decimalDigits()
                guard precision != nil, index < chars.count, chars[index] == "d" else {
                    throw ResourceError.rejected("format_precision_outside_profile")
                }
            }
            guard index < chars.count else { throw ResourceError.rejected("format_missing_specifier") }
            let specifier = chars[index]; index += 1
            guard width == nil || specifier == "d" else {
                throw ResourceError.rejected("format_specifier_or_type_outside_profile")
            }
            if specifier == "%" { output.append("%"); continue }
            guard !consumed else { throw ResourceError.rejected("format_multiple_arguments_outside_profile") }
            let text: String
            switch (specifier,value) {
            case ("d",.integer(let number)):
                let digits = String(number.magnitude)
                let padding = String(repeating: "0", count: max(0, (precision ?? 0) - digits.count))
                let signed = (number < 0 ? "-" : "") + padding + digits
                // Snow raw 0x90a48–0x90a7e pads the converted value with U+0020.
                text = String(repeating: " ", count: max(0, (width ?? 0) - signed.count)) + signed
            case ("x",.integer(let number)), ("X",.integer(let number)):
                text = String(UInt32(bitPattern: number), radix: 16, uppercase: true)
            case ("s",.string(let string)): text = string
            default: throw ResourceError.rejected("format_specifier_or_type_outside_profile")
            }
            output.append(contentsOf: text.unicodeScalars); consumed = true
        }
        let text = String(output)
        guard text.utf8.count <= 8192 else { throw ResourceError.rejected("format_output_limit") }
        return text
    }
}
