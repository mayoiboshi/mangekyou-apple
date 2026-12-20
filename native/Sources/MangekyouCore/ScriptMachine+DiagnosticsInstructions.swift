import Foundation

extension ScriptMachine {
    mutating func debugBreak(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(0)
        // Static FUN_006af4f8 compare/jump evidence dispatches
        // dbrk directly to the common completion block.
        step.action = "debug_break_noop_candidate"
    }

    mutating func debugDialog(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(1)
        // Static FUN_006af4f8 has an empty ddlg arm; shipped
        // scripts carry one field, which that arm does not read.
        step.action = "debug_dialog_noop_candidate"
    }

    mutating func debugTheme(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(1)
        // Static FUN_006af4f8 dispatches dthm to common completion.
        step.action = "debug_theme_noop_candidate"
    }

    mutating func raiseScriptError(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(1)
        let value = try ScriptExpression.parse(record.field(0)).readOnly(in: step.storage, rejectingMutation: "mutating_error_message_operand")
        guard case .string(let message) = value, message.utf8.count <= 8192 else {
            throw ResourceError.rejected("script_error_message_outside_profile")
        }
        // The fixed executable routes `derr` through its shared
        // error recorder/callback chain. The Mac candidate stops
        // through the existing script-failure path so the host
        // can display the message and use its recovery backup.
        throw ResourceError.rejected("script_error: \(message)")
    }
}
