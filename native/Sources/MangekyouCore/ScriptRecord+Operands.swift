import Foundation

extension ScriptRecord {
    func field(_ index: Int) throws -> String {
        guard index < fields.count, fields[index].key == nil else { throw ResourceError.rejected("missing_or_named_operand_outside_profile") }
        return fields[index].raw
    }

    func arity(_ count: Int) throws {
        guard fields.count == count else { throw ResourceError.rejected("unsupported_command_arity") }
    }

    func callLabel(_ slot: Int = 0, in candidate: ScriptStorage, allowsLineLogKeyTerminator: Bool = false) throws -> String {
        let raw = try field(slot)
        if raw.hasPrefix("@@") { return raw }
        let expression: ScriptExpression
        if allowsLineLogKeyTerminator && raw.hasSuffix("=") {
            // Snow raw 0x33be87–0x33beea reduces binary operators only between operands.
            // 0x33b989–0x33b998 takes the first reduced value for the query.
            expression = try ScriptExpression.parse(String(raw.dropLast()))
            guard case .binary("+", _, _) = expression else {
                throw ResourceError.rejected("line_log_key_requires_concatenation_before_terminator")
            }
        } else {
            expression = try ScriptExpression.parse(raw)
        }
        let value = try expression.readOnly(in: candidate, rejectingMutation: "mutating_label_operand_outside_profile")
        guard case .string(let label) = value, label.utf8.count <= 4096 else {
            throw ResourceError.rejected("dynamic_label_requires_bounded_string")
        }
        return label
    }

    /// Evaluate an operand without allowing assignments to escape into the current step.
    func readOperand(_ index: Int, in candidate: ScriptStorage, rejectingMutation issue: String) throws -> ScriptValue {
        try ScriptExpression.parse(field(index)).readOnly(in: candidate, rejectingMutation: issue)
    }
}

extension ScriptExpression {
    func readOnly(in candidate: ScriptStorage, rejectingMutation issue: String) throws -> ScriptValue {
        try evaluate(
            read: { try candidate.read($0) },
            write: { _, _ in throw ResourceError.rejected(issue) },
            readArray: { try candidate.readIndexed($0, $1) })
    }
}
