import Foundation

extension ScriptMachine {
    mutating func setCustomLock(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(1)
        guard entryScope == [ScriptStorage.systemHandle] else {
            throw ResourceError.rejected("lock_mask_requires_system_scope")
        }
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_lock_mask_operand")
        guard let mask = value.integer else {
            throw ResourceError.rejected("lock_mask_requires_integer")
        }
        // 0x6b261e writes +0x15c, separate from lk at +0x158.
        step.storage.systemCustomLockMask = mask
        step.action = "system_custom_lock_mask_candidate"
    }

    mutating func queryLock(_ step: inout ScriptStep, command: String) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        if command == "?lk", entryScope == [ScriptStorage.replacementHandle] {
            try record.arity(0)
            step.storage.clearResultBindings()
            try step.storage.resultInteger(step.storage.replacementEnabled ? 1 : 0)
            step.action = "replacement_lock_query"
            return
        }
        if command == "?lk", [ScriptStorage.fileLogHandle, ScriptStorage.lineLogHandle]
            .contains(entryScope.first ?? 0),
           entryScope.count == 1 {
            try record.arity(0)
            guard let locked = step.storage.fileLogLocked else {
                throw ResourceError.rejected("file_log_lock_unknown")
            }
            // Both 0x6be4c1 and 0x6be752 read the file-log +0x10 byte.
            step.storage.clearResultBindings()
            try step.storage.resultInteger(locked ? 1 : 0)
            step.action = "file_log_lock_query_candidate"
            return
        }
        if command == "?lk", entryScope.count == 1,
           let handle = entryScope.first, step.storage.buttons.contains(handle) {
            try record.arity(0)
            // 0x6c5677 returns whether the button's +0xf09 byte is nonzero.
            guard !step.storage.unknownSavedButtonLocks.contains(handle) else {
                throw ResourceError.rejected("saved_button_lock_unverified")
            }
            step.storage.clearResultBindings()
            try step.storage.resultInteger(step.storage.buttonLocks[handle, default: 0] == 0 ? 0 : 1)
            step.action = "button_lock_query_candidate"
            return
        }
        if command == "?lk", entryScope.count == 1,
           let handle = entryScope.first, let bar = step.storage.bars[handle] {
            try record.arity(0)
            step.storage.clearResultBindings()
            try step.storage.resultInteger(bar.locked ? 1 : 0)
            step.action = "bar_lock_query_candidate"
            return
        }
        try record.arity(0)
        guard entryScope == [ScriptStorage.systemHandle] else {
            throw ResourceError.rejected("lock_query_requires_system_scope")
        }
        // 0x6b25de and 0x6b2636 read their respective lock fields.
        let custom = command == "?lkc"
        if !custom, step.storage.selectsPrimaryScriptSource, step.storage.linkedPrimaryPlayMode != nil {
            guard let mask = step.storage.linkedPrimaryLockMask else {
                throw ResourceError.rejected("primary_system_lock_query_unavailable")
            }
            step.storage.clearResultBindings()
            try step.storage.resultInteger(mask)
            step.action = "primary_system_lock_query_candidate"
            return
        }
        let mask = custom ? step.storage.systemCustomLockMask : step.storage.systemLockMask
        step.storage.clearResultBindings()
        try step.storage.resultInteger(mask)
        step.action = custom ? "system_custom_lock_query_candidate" : "system_lock_query_candidate"
    }

    mutating func changeLock(_ step: inout ScriptStep) throws {
        let scope = try step.storage.requireTableScope()
        let record = step.record
        if scope == [ScriptStorage.replacementHandle] {
            try record.arity(1)
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_lock_operand_outside_profile")
            guard let lock = value.integer else {
                throw ResourceError.rejected("replacement_lock_requires_integer")
            }
            // Fifth title 0x6e1b02–0x6e1b28 enables replacement only for zero.
            step.storage.replacementEnabled = lock == 0
            step.action = "replacement_lock"
            return
        }
        if let handle = scope.first,
           scope.count == 1, step.storage.bars[handle] != nil {
            try record.arity(1)
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_lock_operand_outside_profile")
            guard let lock = value.integer else { throw ResourceError.rejected("bar_lock_requires_integer") }
            // 0x6cc2d1 compares with one before calling 0x67f374.
            step.storage.bars[handle]?.setLock(lock == 1)
            step.action = "bar_lock_candidate"
            return
        }
        if !scope.isEmpty && scope.allSatisfy(step.storage.buttons.contains) {
            try record.arity(1)
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_lock_operand_outside_profile")
            guard let lock = value.integer else { throw ResourceError.rejected("button_lock_requires_integer") }
            let lockByte = UInt8(truncatingIfNeeded: lock)
            for handle in scope {
                step.storage.buttonLocks[handle] = lockByte
                var actionMapped = false
                if step.storage.enabledButtons.contains(handle),
                   !step.storage.unknownSavedButtonChecks.contains(handle),
                   step.storage.buttonCheckVisual[handle, default: 0] == 0,
                   !step.storage.buttonActionSelectionUnknown.contains(handle),
                   let resource = step.storage.buttonResources[handle],
                   resource.sourceSHA256 == "53075a5a11b1c853b0986efbe99343c3a627f4365b097c3586aa565663f156de",
                   imageMotionNames?(resource) == ["*Enable", "*OnMouse", "*OffMouse", "*OnLock", "*OffLock"],
                   let current = step.storage.buttonSelectedMembers[handle], (0...4).contains(current) {
                    // This resource has one locked motion. Snow keeps
                    // it on a repeated lock and selects OffLock on release.
                    let nextAction: Int32 = lockByte != 0 ? 3 : (current == 3 ? 4 : current)
                    if nextAction == current {
                        actionMapped = true
                    } else if let rowFlags = imageLayerFlags?(resource, nextAction),
                              (1...256).contains(rowFlags.count) {
                        step.storage.selectNativeButtonMotion(handle, index: nextAction,
                            at: step.storage.visualTicks, rowFlags: rowFlags)
                        actionMapped = true
                    }
                }
                if actionMapped || lockByte == 0 { step.storage.buttonActionSelectionUnknown.remove(handle) }
                else { step.storage.buttonActionSelectionUnknown.insert(handle) }
                step.storage.unknownSavedButtonLocks.remove(handle)
            }
            step.action = "button_lock_candidate"
            return
        }
        if scope == [ScriptStorage.lineLogHandle] {
            try record.arity(1)
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_lock_operand_outside_profile")
            guard let lock = value.integer else { throw ResourceError.rejected("line_log_lock_requires_integer") }
            // 0x6be730 sets the label-log lock only for integer one.
            step.storage.lineLogLockTag = lock == 1 ? 1 : 0
            step.action = "line_log_lock_tag_candidate"
            return
        }
        if scope == [ScriptStorage.fileLogHandle] {
            try record.arity(1)
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_lock_operand_outside_profile")
            guard let flag = value.integer else {
                throw ResourceError.rejected("file_log_lock_requires_integer")
            }
            step.storage.fileLogLocked = flag == 1 // 0x6b9f15
            step.action = "file_log_lock_candidate"
            return
        }
        if scope == [ScriptStorage.systemKeyHandle] {
            try record.arity(1)
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_lock_operand_outside_profile")
            guard let lock = value.integer else {
                throw ResourceError.rejected("system_key_lock_requires_integer")
            }
            // 0x6ba34d inverts the operand before the byte setter at 0x696670.
            step.storage.systemKeyEnabled = lock == 0
            step.action = "system_key_lock_candidate"
            return
        }
        guard scope == [ScriptStorage.systemHandle],
              record.fields.count <= 1 else {
            throw ResourceError.rejected("system_lock_scope_or_arity")
        }
        if record.fields.isEmpty {
            step.storage.systemLockMask = 0x0fff_ffff
        } else {
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_lock_operand_outside_profile")
            guard let mask = value.integer else {
                throw ResourceError.rejected("system_lock_requires_integer")
            }
            step.storage.systemLockMask = mask
        }
        step.action = "system_lock_mask_candidate"
    }
}
