import Foundation

extension ScriptMachine {
    mutating func configureGesture(_ step: inout ScriptStep, command: String) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        func mode(_ slot: Int) throws -> Int32 {
            let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_gesture_operand")
            if case .string(let text) = value { return ScriptExpression.integerTextCache(text) ?? 0 }
            guard let integer = value.integer else { throw ResourceError.rejected("gesture_mode_requires_integer") }
            return integer
        }
        if command == "bsv" || command == "?bsv" {
            guard entryScope == [ScriptStorage.inputHandle] else {
                throw ResourceError.rejected("input_bsv_scope_required")
            }
            if command == "bsv" {
                try record.arity(2)
                // Snow's setters and queries use input fields +0x174 and +0x178.
                step.storage.inputBsv = (try mode(0), try mode(1))
                step.action = "input_bsv_settings_candidate"
            } else {
                try record.arity(0)
                guard let (first, second) = step.storage.inputBsv else {
                    throw ResourceError.rejected("input_bsv_defaults_unverified")
                }
                step.storage.clearResultBindings()
                try step.storage.setConfigResultArray([.integer(first), .integer(second)], string: false)
                step.action = "input_bsv_query_candidate"
            }
            return
        }
        if command == "mge",
           entryScope == [ScriptStorage.configHandle] {
            try record.arity(1)
            let value = try mode(0)
            guard var configuration = step.storage.configuration else {
                throw ResourceError.rejected("config_object_missing")
            }
            guard try configuration.value(for: "MouseGestureEnable") != nil else {
                throw ResourceError.rejected("config_setting_key_missing")
            }
            // Inferred from the Snow config script and native mge setting-cache branch.
            try configuration.setValue(String(value), for: "MouseGestureEnable")
            step.storage.configuration = configuration
            step.storage.mouseGestureMode = value
            step.action = "config_mouse_gesture_enable_write_inferred"
            return
        }
        guard entryScope == [ScriptStorage.inputHandle],
              (1...(command == "mge" ? 1 : 2)).contains(record.fields.count) else {
            throw ResourceError.rejected("input_gesture_scope_or_arity")
        }
        if command == "mge" {
            step.storage.mouseGestureMode = try mode(0) // 0x6ca89c
            step.action = "input_mouse_gesture_mode_candidate"
        } else {
            let option = record.fields.count == 2 ? try mode(1) : 1
            step.storage.swipeSettings = (try mode(0), option) // 0x6ca9e1 / 0x6caa21
            step.action = "input_swipe_mode_candidate"
        }
    }

    mutating func queryClick(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard entryScope == [ScriptStorage.inputHandle] else {
            throw ResourceError.rejected("input_screen_click_query_scope")
        }
        // Snow's input-query branch at 0x6de13a reads an input byte
        // and writes ResultInt without consuming the following event.
        // The host maps that byte to its pending pointer-click flag.
        step.storage.clearResultBindings()
        try step.storage.resultInteger(pendingClick ? 1 : 0)
        step.action = pendingClick ? "input_screen_click_pending_query_inferred" :
            "input_screen_click_empty_query_inferred"
    }

    mutating func consumeClick(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard entryScope == [ScriptStorage.inputHandle],
              stopCallbackFrameDepth != nil else {
            throw ResourceError.rejected("input_click_query_outside_profile")
        }
        // 0x6c9b4c scans type-8 events separately; a synthetic
        // button-only event leaves pendingClick false. A real
        // pointer click may also carry a selected button; `sc`
        // reports that click before the following `gbc` consumes it.
        step.storage.clearResultBindings()
        try step.storage.resultInteger(pendingClick ? 1 : 0)
        step.action = pendingClick ? "input_click_consumed_candidate" : "input_click_empty_cycle_candidate"
        pendingClick = false
    }

    mutating func readInput(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        let albumPointerCycle =
            (record.location.sourceFile == "data7.pack/script/albummode/viewfunction.s" ||
             record.location.sourceFile == "data8.pack/script/albummode/viewfunction.s") &&
            record.location.sourceSHA256 == "bd2f6bd7af440ce72de0a34f11f1b6495279ca138dd1a246aa58f52e2bb84ad8" &&
            record.location.lineNumber == 299
        if !isLinkedLogTask && !albumPointerCycle { try record.arity(2) }
        let keys = try record.fields.indices.map { try record.field($0) }
        let standardKeys = keys == ["$10002", "$1001B"]
        let albumKeys = albumPointerCycle && pointerPosition != nil &&
            keys == ["$10002", "$1001B", "$400F0", "$400F1"]
        let logKeys = isLinkedLogTask && keys == ["$10002", "$1001B", "$10009"]
        let logWheel = isLinkedLogTask && keys == ["$400F0", "$400F1"]
        let logNavigation = isLinkedLogTask && keys == ["$00026", "$00028", "$00021", "$00022",
            "$30026", "$30028", "$30021", "$30022", "$2000D"]
        // In the Snow gallery, a left click outside the grid falls through
        // gbc to the right-button/Escape query. Neither key was pressed.
        let galleryMiss = pendingClick && pointerPosition != nil && pendingButton == nil &&
            !pendingLoadEscape && standardKeys &&
            record.location.sourceSHA256 == "3001c57648b38b62d829447a69e7a11e14b2f989e76b259bd1d031169c4efbf1" &&
            record.location.rangeSHA256 == "11f33d3b3c4957a057b306056e523ad5863408e46eae5cf5c1c1acd0ed1d3e89"
        guard entryScope == [ScriptStorage.inputHandle],
              stopCallbackFrameDepth != nil,
              (pointerPosition != nil || pendingLoadEscape || pendingDialogueLogNavigation != nil ||
               pendingDialogueLogWheel != nil || barInputCallbackActive),
              !pendingClick || galleryMiss, standardKeys || albumKeys || logKeys || logWheel || logNavigation else {
            throw ResourceError.rejected("input_key_range_outside_pointer_profile")
        }
        // 0x6ca240 dispatches k2 to 0x6ca068. The inclusive key scan
        // clears results at 0x6ca12c and writes only matching keys.
        step.storage.clearResultBindings()
        let escape = pendingLoadEscape && (standardKeys || logKeys)
        if logNavigation, let navigation = pendingDialogueLogNavigation {
            try step.storage.resultInteger(navigation.keyCode)
            pendingDialogueLogNavigation = nil
            step.action = "input_dialogue_log_navigation_candidate"
        } else if logWheel, let wheel = pendingDialogueLogWheel {
            // 0x5a3851–0x5a387a publishes F0 or F1 and retains the signed wheel delta for ?mw.
            try step.storage.resultInteger(wheel > 0 ? 0x400f0 : 0x400f1)
            step.action = "input_dialogue_log_wheel_candidate"
        } else {
            try step.storage.resultInteger(escape ? 0x1001b : 0)
            step.action = escape ? "input_load_escape_candidate" : "input_key_range_empty_pointer_cycle_candidate"
            if escape { pendingLoadEscape = false }
        }
    }

    mutating func resetSwipe(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(1)
        guard isLinkedLogTask, entryScope == [ScriptStorage.inputHandle],
              try record.field(0) == "1" else { throw ResourceError.rejected("input_swipe_reset_outside_profile") }
        // 0x6caaa3 clears the active swipe at 0x5a48a8. This host path has no active swipe.
        step.action = "input_dialogue_log_swipe_reset_candidate"
    }

    mutating func queryWheel(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard isLinkedLogTask, stopCallbackFrameDepth != nil,
              entryScope == [ScriptStorage.inputHandle] else {
            throw ResourceError.rejected("dialogue_log_wheel_query_outside_profile")
        }
        step.storage.clearResultBindings()
        try step.storage.resultInteger(pendingDialogueLogWheel ?? 0)
        step.action = "input_dialogue_log_wheel_delta_candidate"
    }

    mutating func queryBarChange(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard entryScope == [ScriptStorage.inputHandle], stopCallbackFrameDepth != nil else {
            throw ResourceError.rejected("input_scope_required")
        }
        if inspectUnrenderedBars, pointerPosition != nil, !barInputCallbackActive,
           step.storage.bars.values.contains(where: { $0.enabled }) {
            throw ResourceError.rejected("bar_pointer_input_unsupported")
        }
        // 0x6c9cc4 searches type 9 objects for an input-change marker.
        // Input production and native marker aging remain unsupported.
        try step.storage.setBarChangeResults()
        step.action = "input_bar_change_result_candidate"
    }

    mutating func queryButtonEvent(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard entryScope == [ScriptStorage.inputHandle],
              stopCallbackFrameDepth != nil else {
            throw ResourceError.rejected("button_event_scope_required")
        }
        let handle = pendingButton ?? ScriptStorage.nullHandle
        let resultIndex = step.storage.buttonUserIntegers[handle]?[0] ?? 0
        try step.storage.setButtonResults(handle: handle, label: stopCallbackTarget(handle) ?? "",
                                       resultIndex: resultIndex)
        try step.storage.setButtonEventResultRegisters(handle: handle)
        if let values = step.storage.buttonUserIntegers[handle] {
            try step.storage.setConfigResultArray((0..<4).map { .integer(values[$0] ?? 0) }, string: false)
        }
        pendingButton = nil
        step.action = "input_button_result_candidate"
    }

    mutating func resumeCallback(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(0)
        guard stopCallbackFrameDepth == step.storage.frames.count, stopCallback != nil else {
            throw ResourceError.rejected("play_outside_stop_callback")
        }
        stopCallback = nil
        timedStopRequest = nil
        step.action = "stop_callback_play_candidate"
    }

    mutating func readPointer(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard entryScope == [ScriptStorage.inputHandle],
              let pointerPosition = pointerPosition ?? lastPointerPosition else {
            throw ResourceError.rejected("input_pointer_sample_required")
        }
        // Snow's operandless mp (raw 0x373eed) and ?mp (raw 0x3740c8)
        // read the same two persistent input-manager fields.
        step.storage.clearResultBindings()
        try step.storage.setConfigResultArray([.integer(pointerPosition.x),.integer(pointerPosition.y)],string: false)
        step.action = "input_pointer_query_candidate"
    }

    mutating func queryWindowPosition(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(1)
        guard entryScope == [ScriptStorage.inputHandle] else {
            throw ResourceError.rejected("input_window_position_query_outside_profile")
        }
        let operand = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_input_window_operand")
        guard operand.integer != nil else {
            throw ResourceError.rejected("input_window_position_query_requires_integer")
        }
        // FUN_006ca1b4 writes eight values through FUN_005a4f20.
        // The Mac player uses a fixed 1280x720 logical input canvas
        // and has no native pan subobject, so expose its zero-pan,
        // zero-origin baseline. Active native pan/motion state is
        // intentionally not projected into this candidate.
        step.storage.clearResultBindings()
        try step.storage.setConfigResultArray([
            .integer(0), .integer(0), .integer(0), .integer(-1),
            .integer(0), .integer(0), .integer(0), .integer(0)
        ], string: false)
        step.action = "input_window_position_fixed_canvas_candidate"
    }
}
