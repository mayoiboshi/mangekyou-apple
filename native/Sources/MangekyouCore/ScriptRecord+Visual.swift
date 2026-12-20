import Foundation

extension ScriptRecord {
    func setColor(to candidate: inout ScriptStorage) throws -> String {
        let action: String
        let scope = try candidate.requireTableScope()
        if scope == [ScriptStorage.mathHandle] {
            try arity(4)
            func integerOperand(_ slot: Int) throws -> Int32 {
                let value = try readOperand(slot, in: candidate, rejectingMutation: "mutating_math_color_operand")
                guard let integer = value.integer else {
                    throw ResourceError.rejected("math_color_operand_requires_integer")
                }
                return integer
            }
            // Snow's native dispatcher maps the four authored operands to
            // FUN_005d0bf4 parameters 3, 2, 6, and 4. Its absent fifth
            // operand is parsed as integer zero by FUN_006c2bf8.
            let parameter3 = try integerOperand(0)
            let parameter2 = try integerOperand(1)
            let parameter6 = try integerOperand(2)
            let parameter4 = try integerOperand(3)
            let parameter5: Int32 = 0
            if parameter5 >= 0 {
                var state = candidate.mathColorCandidateState
                let next2 = parameter2 == -1 ? (state.parameter2 ?? 0) :
                    min(255, max(0, parameter2))
                let next3 = parameter3 == -1 ? (state.parameter3 ?? 0) :
                    min(0x00ff_ffff, max(0, parameter3))
                let next6 = parameter6 == -1 ? (state.parameter6 ?? 0) :
                    min(0x00ff_ffff, max(0, parameter6))
                if parameter4 > -2 { state.parameter4 = parameter4 }
                let changed = state.parameter5 != parameter5 ||
                    state.parameter2 != next2 || state.parameter3 != next3 || state.parameter6 != next6
                if changed {
                    state.parameter2 = next2
                    state.parameter3 = next3
                    state.parameter5 = parameter5
                    state.parameter6 = next6
                    if parameter5 == 0 {
                        state.currentParameter2 = next2
                        state.currentParameter3 = next3
                        state.currentParameter6 = next6
                    }
                }
                candidate.mathColorCandidateState = state
            }
            action = "math_color_component_state_candidate_inferred"
            return action
        }
        guard scope.count == 1, let handle = scope.first else {
            throw ResourceError.rejected("color_requires_single_scope")
        }
        let camera = handle == ScriptStorage.cameraHandle
        guard camera ? (3...4).contains(self.fields.count) :
            candidate.images[handle] != nil && (4...5).contains(self.fields.count) else {
            throw ResourceError.rejected("color_scope_or_arity_outside_profile")
        }
        let values = try self.fields.indices.map { slot in
            let value = try readOperand(slot, in: candidate, rejectingMutation: "mutating_camera_operand")
            guard let integer = value.integer else { throw ResourceError.rejected("camera_color_requires_integer") }
            return integer
        }
        if camera {
            // 0x6b9975 forwards four integers to the camera color component.
            candidate.v11Camera.color(alpha: values[0], rgb: values[1], duration: values[2],
                                      loop: values.count == 4 ? values[3] : 0, at: candidate.visualTicks)
            action = "camera_color_request_candidate"
        } else {
            // 0x6c6d98 forwards the five image operands to 0x5acb8c.
            // 0x5acb8c maps operands 3/4/5 to repeat count, duration,
            // and the second 24-bit color channel respectively.
            let add: Int32 = values.count == 5 ? values[4] : 0
            if var image = candidate.images[handle] {
                image.colorRequest = (values[0], values[1], values[2], values[3], add)
                if values[3] >= 0 {
                    let previousMultiply = image.colorMultiply ?? 0x00ff_ffff
                    let previousAdd = image.colorAdd ?? 0
                    let rgbWasChanging = image.colorTransitionActive && image.colorTransitionChangesRGB != false
                    if values[1] != -1 { image.colorMultiply = min(0x00ff_ffff, max(0, values[1])) }
                    if add != -1 { image.colorAdd = min(0x00ff_ffff, max(0, add)) }
                    if values[2] > -2 { image.colorRepeatCount = values[2] }
                    image.colorTransitionActive = values[3] > 0
                    image.colorTransitionChangesRGB = image.colorTransitionActive &&
                        (rgbWasChanging || previousMultiply != (image.colorMultiply ?? 0x00ff_ffff) ||
                         previousAdd != (image.colorAdd ?? 0))
                }
                candidate.images[handle] = image
            }
            // 0x5acb64 clamps explicit alpha; 0x5acc5c copies the zero-duration endpoint.
            if values[0] != -1, values[3] >= 0, var image = candidate.images[handle] {
                let alpha = UInt8(clamping: values[0])
                let origin = image.presentedOpacity
                if values[3] == 0 || origin == alpha {
                    image.immediateOpacity = alpha
                    image.opacityEndpoint = nil
                } else {
                    image.immediateOpacity = origin
                    image.opacityEndpoint = (alpha, values[3], values[3], values[2])
                }
                candidate.images[handle] = image
            }
            action = "image_color_request_candidate"
        }
        return action
    }

    func setPriority(to candidate: inout ScriptStorage) throws -> String {
        let action: String
        let scope = try candidate.requireTableScope()
        if scope.count == 1, let handle = scope.first, candidate.images[handle] != nil {
            try arity(1)
            let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_image_priority_operand")
            guard let priority = value.integer else {
                throw ResourceError.rejected("image_priority_requires_integer")
            }
            // 0x6c65a9 writes the base object's +0x14 word. The objd writer saves that same word.
            candidate.savedObjectBaseWords[handle] = priority
            action = "image_base_priority_candidate"
            return action
        }
        try arity(2)
        guard scope == [ScriptStorage.cameraHandle] else {
            throw ResourceError.rejected("camera_priority_requires_camera_scope")
        }
        let priorities = try self.fields.indices.map { slot in
            let value = try readOperand(slot, in: candidate, rejectingMutation: "mutating_camera_operand")
            guard let integer = value.integer else { throw ResourceError.rejected("camera_priority_requires_integer") }
            return integer
        }
        // 0x68243c keeps the previous values if the range is reversed.
        if priorities[0] <= priorities[1] {
            candidate.cameraPriorities = (priorities[0],priorities[1])
        }
        action = "camera_priority_candidate"
        return action
    }

    func queryPriority(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(0)
        guard entryScope.count == 1,
              let handle = entryScope.first, candidate.images[handle] != nil else {
            throw ResourceError.rejected("image_priority_query_requires_image_scope")
        }
        // 0x6c65c1 reads the base word independently of the position.
        candidate.clearResultBindings()
        try candidate.resultInteger(candidate.savedObjectBaseWords[handle] ?? 0)
        return "image_base_priority_query_candidate"
    }

    func visualAnchor(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let action: String
        let scope = try candidate.requireTableScope()
        guard scope.count == 1, let handle = scope.first,
              candidate.images[handle] != nil || candidate.messages[handle] != nil ||
                candidate.buttons.contains(handle) else {
            throw ResourceError.rejected("visual_anchor_requires_drawable_scope")
        }
        if command == "?anc" {
            try arity(0)
            candidate.clearResultBindings()
            try candidate.resultString(candidate.visualAnchorNames[handle] ?? "")
            action = "visual_anchor_query_candidate"
            return action
        }
        try arity(1)
        let name: String
        let reference: String
        switch try ScriptExpression.parse(field(0)) {
        case .name(let raw):
            name = raw
            reference = raw
        case .indexed(let raw, let coordinate):
            let index = try coordinate.readOnly(in: candidate, rejectingMutation: "mutating_visual_anchor_operand")
            guard let integer = index.integer, integer >= 0 else {
                throw ResourceError.rejected("visual_anchor_index_outside_profile")
            }
            name = raw
            reference = "\(raw)[\(integer)]"
        default:
            throw ResourceError.rejected("visual_anchor_requires_named_image")
        }
        // 0x6c6992 stores the resolved object name, which the image writer can persist.
        guard reference.utf16.count <= 4096, candidate.lookupCategory(name) == 2,
              let anchor = candidate.visualAnchorTarget(reference) else {
            throw ResourceError.rejected("visual_anchor_requires_named_image")
        }
        // The native image reset zeros placement and sets default scale (0x5ae22d–0x5ae292).
        if candidate.images[anchor]?.resource == nil, candidate.images[anchor]?.placement == nil {
            candidate.images[anchor]?.placement = [0, 0, 0]
        }
        candidate.visualAnchorNames[handle] = reference
        action = "visual_anchor_set_candidate"
        return action
    }

    func queryImageEnabled(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(0)
        guard entryScope.count == 1,
              let handle = entryScope.first,
              let image = candidate.images[handle] else {
            throw ResourceError.rejected("image_enable_query_requires_image_scope")
        }
        // 0x6c7aba reads the enable byte via 0x5ad0dc.
        candidate.clearResultBindings()
        try candidate.resultInteger(image.enabled ? 1 : 0)
        return "image_enable_query_candidate"
    }

    func queryDrawChannel(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(0)
        guard entryScope.count == 1,
              let handle = entryScope.first,
              let channel = candidate.images[handle]?.drawChannel else {
            throw ResourceError.rejected("image_draw_channel_unavailable")
        }
        candidate.clearResultBindings()
        try candidate.resultInteger(channel)
        return "image_draw_channel_query_candidate"
    }

    func setDrawableRectangle(to candidate: inout ScriptStorage) throws -> String {
        try arity(4)
        let scope = try candidate.requireTableScope()
        guard scope.count == 1, let handle = scope.first,
              candidate.images[handle] != nil || candidate.buttons.contains(handle) else {
            throw ResourceError.rejected("drawable_rectangle_requires_drawable_scope")
        }
        // 0x6c766a forwards four operands to 0x5ae1c8, which stores them verbatim.
        candidate.drawableRectangles[handle] = try self.fields.indices.map { slot in
            let value = try readOperand(slot, in: candidate, rejectingMutation: "mutating_drawable_rectangle_operand")
            guard let integer = value.integer else {
                throw ResourceError.rejected("drawable_rectangle_requires_integer")
            }
            return integer
        }
        if candidate.savedButtonTextOpaque[handle] != nil {
            candidate.dirtySavedButtonText.insert(handle)
        }
        return "drawable_rectangle_candidate"
    }

    func configureDrawing(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let scope = try candidate.requireTableScope()
        let action: String
        if ["in", "?in", "out", "?out"].contains(command),
           scope == [ScriptStorage.systemHandle] {
            let output = command == "out" || command == "?out"
            let primaryMask = candidate.selectsPrimaryScriptSource
                ? (output ? candidate.linkedPrimaryOutputMask : candidate.linkedPrimaryInputMask) : nil
            let usesPrimary = primaryMask != nil
            if command == "?in" || command == "?out" {
                try arity(0)
                // 0x6b2d72 / 0x6b2de9 read fields +0x164 / +0x168.
                let mask = primaryMask ?? (output ? candidate.systemOutputMask : candidate.systemInputMask)
                candidate.clearResultBindings()
                try candidate.resultInteger(mask)
                action = output ? "system_output_mask_query_candidate" : "system_input_mask_query_candidate"
            } else {
                // 0x6b2d2b / 0x6b2da2 reset each mask when no operand is supplied.
                var mask: Int32 = 0xffffff
                if !self.fields.isEmpty {
                    try arity(1)
                    let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_system_input_mask")
                    guard let integer = value.integer else {
                        throw ResourceError.rejected("system_input_mask_requires_integer")
                    }
                    mask = integer
                }
                if output {
                    if usesPrimary { candidate.linkedPrimaryOutputMask = mask }
                    else { candidate.systemOutputMask = mask }
                } else if usesPrimary { candidate.linkedPrimaryInputMask = mask }
                else { candidate.systemInputMask = mask }
                action = output ? "system_output_mask_write_candidate" : "system_input_mask_write_candidate"
            }
            return action
        }
        guard command != "?in" && command != "?out" else { throw ResourceError.rejected("unsupported_command") }
        try arity(1)
        let imageHandle = scope.count == 1 ? scope.first : nil
        let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_effect_operand_outside_profile")
        if command == "in" || command == "out" {
            guard !scope.isEmpty, let mask = value.integer else {
                throw ResourceError.rejected("drawable_mask_requires_scope_and_integer")
            }
            for handle in scope {
                if candidate.buttons.contains(handle) {
                    // The shared drawable handler writes +0xbf5 / +0xbf9.
                    if command == "in" { candidate.buttonInputMasks[handle] = mask }
                    else { candidate.buttonOutputMasks[handle] = mask }
                } else if candidate.messages[handle] != nil {
                    if command == "in" { candidate.messages[handle]?.inputMask = mask }
                    else { candidate.messages[handle]?.outputMask = mask }
                } else if candidate.images[handle] != nil {
                    if command == "in" { candidate.images[handle]?.inputMask = mask }
                    else { candidate.images[handle]?.outputMask = mask }
                } else {
                    throw ResourceError.rejected("drawable_mask_requires_drawable_scope")
                }
            }
            action = "drawable_\(command)_mask_candidate"
            return action
        }
        if command == "dc", let handle = imageHandle,
           var message = candidate.messages[handle] {
            guard let integer = value.integer else {
                throw ResourceError.rejected("message_setting_requires_integer")
            }
            // 0x6cba9d validates the channel; 0x67ea0c forwards it to all three image components.
            guard (0...3).contains(integer) else {
                throw ResourceError.rejected("message_draw_channel_outside_profile")
            }
            message.drawChannel = integer
            candidate.messages[handle] = message
            action = "message_\(command)_setting_candidate"
            return action
        }
        if command != "bg", let handle = imageHandle, var image = candidate.images[handle] {
            guard let integer = value.integer else {
                throw ResourceError.rejected("image_setting_requires_integer")
            }
            switch command {
            case "dc":
                // 0x5acf1c stores the channel in the image and its component.
                guard (0...3).contains(integer) else { throw ResourceError.rejected("image_draw_channel_outside_profile") }
                image.drawChannel = integer
            case "ps":
                if let elapsed = image.motionElapsedHundredths(at: candidate.visualTicks) {
                    image.motionElapsedBeforeSpeedChange = elapsed
                    image.motionStartTick = candidate.visualTicks
                }
                let rate = min(3000, max(0, integer))
                if image.hasExtendedContainerMetadata, !image.isTheoraResource,
                   (image.playbackSpeed ?? 100) == 100, rate != 100 {
                    image.hasIndependentActionClock = true
                }
                image.playbackSpeed = rate
            default: throw ResourceError.rejected("unsupported_image_setting")
            }
            candidate.images[handle] = image
            action = "image_\(command)_setting_candidate"
            return action
        }
        guard scope == [ScriptStorage.effectHandle], command == "dc" || command == "bg" else {
            throw ResourceError.rejected("effect_or_image_scope_required")
        }
        if command == "bg" {
            guard let color = value.integer else { throw ResourceError.rejected("effect_background_requires_integer") }
            // 0x693a20 forces opaque alpha before storing the color.
            candidate.effectBackgroundColor = UInt32(bitPattern: color) | 0xff00_0000
            action = "effect_background_candidate"
            return action
        }
        // 0x6b62dd calls the byte setter at 0x693c3c.
        guard value.integer == 3 else { throw ResourceError.rejected("effect_dc_index_outside_profile") }
        candidate.effectField5F = 3
        action = "effect_dc_field_write_candidate"
        return action
    }

    func setMotionMode(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        let action: String
        if command == "tf", entryScope.count == 1,
           let handle = entryScope.first, candidate.movies[handle] != nil {
            try arity(1)
            let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_movie_operand_outside_profile")
            guard let integer = value.integer else { throw ResourceError.rejected("movie_filter_requires_integer") }
            // 0x6b8c71 stores the low byte.
            candidate.movies[handle]?.textureFilter = UInt8(truncatingIfNeeded: integer)
            action = "theora_texture_filter_candidate"
            return action
        }
        guard (1...2).contains(self.fields.count),
              let handle = entryScope.first,
              entryScope.count == 1,
              handle == ScriptStorage.cameraHandle ||
                candidate.images[handle] != nil ||
                (command == "alg2" && candidate.messages[handle] != nil) ||
                (command == "mm" && candidate.buttonResources[handle] != nil) else {
            throw ResourceError.rejected("motion_mode_requires_loaded_scope")
        }
        if handle == ScriptStorage.cameraHandle {
            guard command != "alg2" && command != "alg" else { throw ResourceError.rejected("image_alignment_requires_image_scope") }
            try arity(command == "mm" ? 2 : 1)
        } else if command != "mm" {
            try arity(command == "alg2" || command == "alg" ? 2 : 1)
        }
        let operands: [Int32] = try self.fields.indices.map { slot in
            let value = try readOperand(slot, in: candidate, rejectingMutation: "mutating_image_operand_outside_profile")
            guard let integer = value.integer else { throw ResourceError.rejected("image_operand_requires_integer") }
            return integer
        }
        if handle == ScriptStorage.cameraHandle {
            if command == "bm" {
                // 0x68215c only stores blend indices 0...14.
                if (0..<15).contains(operands[0]) {
                    candidate.cameraBlendMode = operands[0]
                }
                action = "camera_blend_mode_candidate"
            } else if command == "tf" {
                action = candidate.configureCameraTextureFilter(operands[0])
            } else {
                // 0x682448 stores a full-width mode and clamps strength.
                candidate.cameraMotion = (operands[0],min(200,max(0,operands[1])))
                action = "camera_motion_mode_candidate"
            }
            return action
        }
        if command == "bm" {
            // Unlike the camera setter, 0x5acb5c stores the complete integer.
            candidate.images[handle]?.blendMode = operands[0]
            action = "image_blend_mode_candidate"
            return action
        }
        if command == "alg2" || command == "alg" {
            // 0x5adb2c stores both alignment operands as integers.
            // 0x6c6762–0x6c676d multiplies alg operands by 50.
            let x = command == "alg" ? operands[0] &* 50 : operands[0]
            let y = command == "alg" ? operands[1] &* 50 : operands[1]
            if candidate.messages[handle] != nil {
                candidate.messages[handle]?.alignment = (x,y)
                action = "message_alignment_candidate"
            } else {
                candidate.images[handle]?.alignment = (x,y)
                action = "image_alignment_candidate"
            }
            return action
        }
        if command == "tf" {
            // 0x6c73da writes the image filter field without a loaded-resource gate.
            candidate.images[handle]?.textureFilter = operands[0]
            action = "image_texture_filter_candidate"
            return action
        }
        // Original setter at 0x5ac770 stores a byte and clamps the second integer.
        let motion = ScriptStorage.MotionSettings(mode: UInt8(truncatingIfNeeded: operands[0]),
            strength: operands.count == 2 ? min(200,max(0,operands[1])) : 100)
        if candidate.buttons.contains(handle) {
            candidate.buttonMotion[handle] = motion
            action = "button_motion_mode_candidate"
        } else {
            candidate.images[handle]?.motion = motion
            action = "image_motion_mode_candidate"
        }
        return action
    }

    func queryPlacementOrPlayback(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        var action: String
        try arity(0)
        if entryScope == [ScriptStorage.systemHandle] {
            // 0x6b23dd reads the system play-mode byte.
            candidate.clearResultBindings()
            let mode = candidate.selectsPrimaryScriptSource
                ? candidate.linkedPrimaryPlayMode ?? candidate.systemPlayMode : candidate.systemPlayMode
            try candidate.resultInteger(mode)
            action = "system_play_mode_query_candidate"
            return action
        }
        if entryScope.count == 1,
           let handle = entryScope.first, let movie = candidate.movies[handle] {
            // 0x6b871b exposes the playback byte as ResultInt[0].
            candidate.clearResultBindings()
            try candidate.resultInteger((movie.remainingTicks ?? 0) > 0 ? 1 : 0)
            action = "theora_play_status_query_candidate"
            return action
        }
        if entryScope.count == 1,
           let stream = entryScope.first, ScriptStorage.isStreamHandle(stream) {
            // Dispatch 0x6b5226 maps the stream state to stopped,
            // finite playback, or indefinite playback in ResultInt[0].
            let channel = candidate.soundChannels[stream]
            let status: Int32 = channel?.playing == true ? (channel?.loopRequest == -1 ? 2 : 1) : 0
            candidate.clearResultBindings()
            try candidate.resultInteger(status)
            action = "sound_play_status_query_candidate"
            return action
        }
        guard let handle = entryScope.first,
              entryScope.count == 1,
              let placement = candidate.images[handle]?.placement ?? candidate.messages[handle]?.placement ?? candidate.buttonPlacement[handle] else {
            throw ResourceError.rejected("image_position_requires_placement")
        }
        guard (candidate.placementTransitions[handle]?.elapsed ?? 0) == 0 else {
            throw ResourceError.rejected("intermediate_motion_position_outside_profile")
        }
        // The native getters read the drawable's own placement.
        candidate.clearResultBindings()
        try candidate.setConfigResultArray(placement.map(ScriptValue.integer),string: false)
        action = candidate.buttons.contains(handle) ? "button_position_query_candidate" : "image_position_query_candidate"
        if candidate.messages[handle] != nil { action = "message_position_query_candidate" }
        return action
    }

    func setGeneratorFilter(to candidate: inout ScriptStorage) throws -> String {
        let action: String
        try arity(2)
        let scope = try candidate.requireTableScope()
        // Native 0x6b9843 dispatches against the scoped camera
        // object directly; cameraInitialized is not a native
        // precondition for the g2 filter/reset operation.
        guard scope.count == 1, let handle = scope.first,
              handle == ScriptStorage.cameraHandle || candidate.images[handle] != nil || candidate.messages[handle] != nil else {
            throw ResourceError.rejected("generator_requires_initialized_scope")
        }
        func generatorOperand(_ slot: Int) throws -> ScriptValue {
            try readOperand(slot, in: candidate, rejectingMutation: "mutating_camera_operand")
        }
        guard case .string(let filter) = try generatorOperand(0), filter.utf8.count <= 8192,
              let reset = try generatorOperand(1).integer else {
            throw ResourceError.rejected("camera_generator_filter_operand_outside_profile")
        }
        // 0x6b9843 and 0x682464 reset the filter component when the flag equals one.
        let camera = handle == ScriptStorage.cameraHandle
        guard var filters = camera ? candidate.cameraGeneratorFilterRequests
            : candidate.images[handle]?.generatorFilterRequests ?? candidate.messages[handle]?.generatorFilterRequests else {
            throw ResourceError.rejected("generator_requires_initialized_scope")
        }
        if reset == 1 { filters.removeAll() }
        guard filters.count < 64 else { throw ResourceError.rejected("generator_filter_request_limit") }
        filters.append(filter)
        if camera {
            candidate.cameraGeneratorFilterRequests = filters
            candidate.v11Camera.setFilter(filter, reset: reset == 1, at: candidate.visualTicks)
            action = "camera_generator_filter_request_candidate"
        } else if candidate.messages[handle] != nil {
            // 0x6b9394 selects the message receiver before the shared g2 dispatch.
            candidate.messages[handle]?.generatorFilterRequests = filters
            action = "message_generator_filter_request_candidate"
        } else {
            let previous = candidate.images[handle]?.generatorFilterRequests.last
            if let initialClock = V11CameraSaveState.imageFilterInitialClock(filter) {
                if reset == 1 || previous != filter {
                    candidate.images[handle]?.generatorFilterModeClock = initialClock
                }
            } else {
                candidate.images[handle]?.generatorFilterModeClock = nil
            }
            candidate.images[handle]?.generatorFilterRequests = filters
            action = "image_generator_filter_request_candidate"
        }
        return action
    }

    func querySaveDisplayMetadata(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(1)
        guard entryScope == [ScriptStorage.saveDataHandle] else {
            throw ResourceError.rejected("save_data_scope_required")
        }
        let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_save_operand_outside_profile")
        guard case .string(let name) = value, try candidate.containsSessionSave(name),
              let metadata = candidate.sessionSaveMetadata[Data(asciiLower(name).utf8)],
              let time = metadata.time else {
            throw ResourceError.rejected("save_display_metadata_unavailable")
        }
        let date = [time.year, time.month, time.day, time.hour, time.minute, time.second]
        guard date.allSatisfy({ $0 != nil }) else {
            throw ResourceError.rejected("save_display_date_unavailable")
        }
        candidate.clearResultBindings()
        try candidate.setConfigResultArray(metadata.strings.map(ScriptValue.string), string: true)
        try candidate.setConfigResultArray(date.compactMap { $0 }.map { .integer(Int32($0)) }, string: false)
        return "session_save_display_metadata_candidate"
    }

    func setDrawOrder(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        let action: String
        try arity(1)
        guard let handle = entryScope.first,
              entryScope.count == 1,
              candidate.buttons.contains(handle) || candidate.images[handle] != nil else {
            throw ResourceError.rejected("button_tab_requires_scope")
        }
        let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_button_tab_operand")
        guard let order = value.integer else { throw ResourceError.rejected("button_tab_requires_integer") }
        if candidate.images[handle] != nil {
            // 0x6c74e1 writes the image field without publishing a result.
            candidate.images[handle]?.tabOrder = order
            action = "image_tab_order_candidate"
            return action
        }
        candidate.buttonTabOrder[handle] = order
        candidate.clearResultBindings()
        try candidate.resultInteger(order)
        action = "button_tab_order_candidate"
        return action
    }
}
