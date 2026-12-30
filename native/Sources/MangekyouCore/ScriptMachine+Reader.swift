import Foundation

extension ScriptMachine {
    func applyBlankLinePrefix(_ step: inout ScriptStep) throws {
        let records = program.document.records
        guard let prefix = step.storage.noWordLineText, !prefix.isEmpty else { return }
        // 0x6963fa applies the empty-line prefix after preprocessing;
        // the preceding record is not used as a condition. The reader
        // excludes labels marked internal before that path.
        if let anchor = program.labelProgressAnchors[pc],
           records[anchor].identifier?.hasPrefix("!") == true { return }
        let fields = prefix.split(separator: ",", omittingEmptySubsequences: false)
        let validSubp = fields.count == 2 && fields[0] == "\\subp"
        let validSub = fields[0] == "\\sub" &&
            (fields.count == 2 || (fields.count == 3 && (fields[2].isEmpty || asciiLower(String(fields[2])) == "self")))
        guard validSubp || validSub else {
            throw ResourceError.rejected("blank_line_prefix_outside_profile")
        }
        let label = String(fields[1])
        // Unknown recursive prefix behavior must not be silently skipped.
        let labelKey = Data(asciiLower(label).utf8)
        guard !step.storage.frames.contains(where: {
            $0.entryLabel.map { Data(asciiLower($0).utf8) == labelKey } ?? false
        }) else {
            throw ResourceError.rejected("blank_line_prefix_recursive_unsupported")
        }
        let destination = try program.label(label)
        guard program.ancestors[destination].isEmpty, step.storage.frames.count < maximumFrames else {
            throw ResourceError.rejected("blank_line_prefix_call_boundary")
        }
        step.storage.frames.append(ScriptFrame(returnIndex: pc+1, returnProgram: program, entryLabel: label,
            completedLineReturnCandidate: true))
        step.next = destination
        step.action = "blank_line_prefix_call_candidate"
    }

    func applyTextPrefix(_ step: inout ScriptStep) throws {
        let record = step.record
        guard let prefix = step.storage.exceptTextPrefix else {
            throw ResourceError.rejected("unsupported_record_\(record.kind.rawValue)")
        }
        let fields = prefix.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 4, (fields[0] == "\\subp" || fields[0] == "\\sub"),
              fields[2].isEmpty || (fields[0] == "\\sub" && asciiLower(String(fields[2])) == "self"),
              fields[3].isEmpty,
              let source = program.sources[Data(record.location.sourceFile.utf8)] else {
            throw ResourceError.rejected("text_prefix_outside_profile")
        }
        let start = record.location.byteOffset
        let end = start + record.location.byteLength
        var lower = 0, upper = source.scalars.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if source.scalars[middle].bytes.lowerBound < start { lower = middle + 1 }
            else { upper = middle }
        }
        let first = lower
        while lower < source.scalars.count, source.scalars[lower].bytes.lowerBound < end { lower += 1 }
        let translated: String?
        if record.kind != .text { translated = nil }
        else if step.storage.isTitle02 { translated = step.repository?.secondLocalization?.line(record.location) }
        else { translated = step.repository?.catalog.firstChinese?.text(record.location) }
        let text = translated ?? source.string(first..<lower)
        let label = String(fields[1])
        let destination = try program.label(label)
        guard text.utf8.count <= 8192, program.ancestors[destination].isEmpty,
              step.storage.frames.count < maximumFrames else {
            throw ResourceError.rejected("text_prefix_call_boundary")
        }
        step.storage.frames.append(ScriptFrame(returnIndex: pc+1, returnProgram: program, entryLabel: label,
            parameterCount: 1, integerParameters: [ScriptExpression.integerTextCache(text) ?? 0] + Array(repeating: 0, count: 15),
            stringParameters: [text] + Array(repeating: "", count: 15), completedLineReturnCandidate: true))
        step.next = destination
        step.action = "text_prefix_call_candidate"
    }

    /// Second-title include_route.s registers a pair of command prefixes
    /// with an inline route number and a pair of tail jumps. Resolve only
    /// the registered forms, retaining the caller's source and frame.
    private mutating func applyRouteTag(_ step: inout ScriptStep, tag: String) throws -> Bool {
        let stem: String
        let target: String
        let numbered: Bool
        switch asciiLower(tag) {
        case "selectset1": (stem,target,numbered) = ("selectset","@@!avg_selectsetcommand",true)
        case "branch1": (stem,target,numbered) = ("branch","@@!avg_branchcommand",true)
        case "selectjmp": (stem,target,numbered) = ("selectjmp","@@!avg_selectflagjmp",false)
        case "branchjmp": (stem,target,numbered) = ("branchjmp","@@!avg_branchjmp",false)
        default: return false
        }
        let key = Data(("^" + stem).utf8)
        guard step.record.fields.isEmpty, let rule = step.storage.replacementRules[key] else {
            throw ResourceError.rejected("route_tag_registration_missing")
        }
        let opcode = numbered ? "sub" : "jmp"
        var fields = rule.value.components(separatedBy: ",")
        guard fields.count >= 3, asciiLower(fields.removeFirst()) == "\\" + opcode,
              asciiLower(fields[0]) == target, asciiLower(fields[1]) == "self" else {
            throw ResourceError.rejected("route_tag_expansion_outside_profile")
        }
        if numbered {
            guard fields.count == 4, asciiLower(fields[2]) == "selffilename", fields[3].isEmpty else {
                throw ResourceError.rejected("route_tag_argument_shape")
            }
            fields[3] = String(tag.dropFirst(stem.count))
        } else {
            if fields.count == 3 && fields[2].isEmpty { fields.removeLast() }
            guard fields.count == 2 else { throw ResourceError.rejected("route_jump_argument_shape") }
        }
        let original = step.record
        let operands = fields.map { ScriptField(raw: $0, key: nil, value: $0, location: original.location) }
        let record = ScriptRecord(kind: .command, command: opcode, identifier: nil,
            fields: operands, location: original.location, lineCount: original.lineCount)
        var expansion = ScriptStep(record: record, storage: step.storage, repository: step.repository,
            nextProgram: step.nextProgram, next: step.next)
        try callOrJump(&expansion, command: opcode)
        if numbered {
            expansion.storage.frames[expansion.storage.frames.count-1].completedLineReturnCandidate = true
        }
        step.storage = expansion.storage
        step.repository = expansion.repository
        step.next = expansion.next
        step.nextProgram = expansion.nextProgram
        step.action = numbered ? "route_tag_call_candidate" : "route_tag_jump_candidate"
        return true
    }

    mutating func applyLineTag(_ step: inout ScriptStep) throws {
        let record = step.record
        if step.storage.isTitle02, step.storage.replacementEnabled, let tag = record.command,
           try applyRouteTag(&step, tag: tag) { return }
        guard step.storage.replacementEnabled, let raw = record.command, record.fields.count <= 16,
              let rule = step.storage.replacementRules[Data(asciiLower("^" + raw).utf8)] else {
            throw ResourceError.rejected("unsupported_record_line_tag")
        }
        // The AVG reader registers caret prefixes through rep. Execute
        // the registered local sub expansion at its source position.
        let fields = rule.value.split(separator: ",", omittingEmptySubsequences: false)
        let packed = fields.count >= 3 && fields[0] == "\\subp" && fields[2].isEmpty
        guard packed || ((2...3).contains(fields.count) && fields[0] == "\\sub" &&
            ((fields.count == 3 && (fields[2].isEmpty || asciiLower(String(fields[2])) == "self")) || record.fields.isEmpty)) else {
            throw ResourceError.rejected("line_tag_replacement_outside_profile")
        }
        let destination = try program.label(String(fields[1]))
        guard program.ancestors[destination].isEmpty else {
            throw ResourceError.rejected("call_target_inside_control_block")
        }
        guard step.storage.frames.count < maximumFrames else {
            throw ResourceError.rejected("call_frame_limit")
        }
        var strings = Array(repeating: "", count: 16)
        var integers = Array(repeating: Int32(0), count: 16)
        let arguments: [(text: String, parameterExpression: String?)]
        let translated: [String]?
        if step.storage.isTitle02 {
            translated = asciiLower(raw) == "select" ? step.repository?.secondLocalization?.choices(record.location) : nil
            if let translated, translated.count != record.fields.count {
                throw ResourceError.rejected("second_selection_arity")
            }
        } else {
            translated = step.repository?.catalog.firstChinese?.arguments(record)
        }
        if packed {
            var tail = fields.dropFirst(3).map(String.init) + (translated ?? record.fields.map(\.raw))
            while tail.last == "" { tail.removeLast() }
            arguments = tail.isEmpty ? [] : [(tail.joined(separator: ","), nil)]
        } else {
            guard record.fields.allSatisfy({ $0.key == nil }) else {
                throw ResourceError.rejected("line_tag_argument_outside_profile")
            }
            arguments = record.fields.enumerated().map { offset, field in
                if let translated {
                    return (translated[offset].replacingOccurrences(of: "\"", with: ""), nil)
                }
                let carriesStringParameter = field.raw.range(
                    of: #"(?i)ParamStr\s*\[\s*[0-9]+\s*\]"#,
                    options: .regularExpression) != nil
                return (field.value, carriesStringParameter ? field.raw : nil)
            }
        }
        for (slot, argument) in arguments.enumerated() {
            guard argument.text.utf8.count <= 8192,
                  (argument.parameterExpression?.utf8.count ?? 0) <= 8192 else {
                throw ResourceError.rejected("line_tag_argument_outside_profile")
            }
            if let expression = argument.parameterExpression {
                let value = try ScriptExpression.parseCallArgument(expression).readOnly(in: step.storage, rejectingMutation: "mutating_line_tag_parameter_outside_profile")
                switch value {
                case .string(let text):
                    guard text.utf8.count <= 8192 else {
                        throw ResourceError.rejected("line_tag_string_parameter_limit")
                    }
                    strings[slot] = text
                    integers[slot] = ScriptExpression.integerTextCache(text) ?? 0
                case .integer(let integer):
                    strings[slot] = String(integer)
                    integers[slot] = integer
                case .object:
                    throw ResourceError.rejected("line_tag_object_parameter_outside_profile")
                }
            } else {
                strings[slot] = argument.text
                integers[slot] = ScriptExpression.integerTextCache(argument.text) ?? 0
            }
        }
        step.storage.frames.append(ScriptFrame(returnIndex: pc+1, returnProgram: program, entryLabel: String(fields[1]),
            parameterCount: Int32(arguments.count), integerParameters: integers, stringParameters: strings,
            completedLineReturnCandidate: true))
        step.next = destination
        step.action = "line_tag_replacement_call_candidate"
    }
}
