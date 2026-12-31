import Foundation

extension ScriptRecord {
    func setColor(to candidate: inout ScriptStorage, nativeCommandProfile: ScriptMachine.NativeCommandProfile) throws -> String {
        let action: String
        let scope = try candidate.requireTableScope()
        guard scope.count == 1, let handle = scope.first else {
            throw ResourceError.rejected("color_requires_single_scope")
        }
        let camera = handle == ScriptStorage.cameraHandle
        let title03ImageColor = !camera && nativeCommandProfile == .title03
        guard camera ? (3...4).contains(self.fields.count) :
            candidate.images[handle] != nil &&
                (title03ImageColor ? self.fields.count == 4 : (4...5).contains(self.fields.count)) else {
            throw ResourceError.rejected("color_scope_or_arity_outside_profile")
        }
        let evaluatedCount = camera ? 3 : self.fields.count
        let values = try (0..<evaluatedCount).map { slot in
            if title03ImageColor, slot < 3, self.fields[slot].raw.isEmpty { return Int32(-1) }
            let value = try readOperand(slot, in: candidate, rejectingMutation: "mutating_camera_operand")
            guard let integer = value.integer else { throw ResourceError.rejected("camera_color_requires_integer") }
            return integer
        }
        if camera {
            // FUN_0054933c reads alpha, RGB and duration, then calls FUN_0051ea60.
            // The setter clamps those fields and persists the auxiliary transition record.
            candidate.cameraColorState.setRequest(alpha: values[0], rgb: values[1], duration: values[2])
            action = "camera_color_transition_candidate"
        } else {
            if var image = candidate.images[handle] {
                if title03ImageColor {
                    // Third-title FUN_00513098 receives alpha, multiply RGB, duration,
                    // and add RGB. Its setters clamp alpha to 8 bits and both colors
                    // to 24 bits; there is no repeat operand in this dispatcher.
                    let duration = values[3]
                    if duration >= 0 {
                        let previous = image.colorRequest
                        let previousAlpha = previous?.alpha ?? Int32(image.opacityEndpoint?.value ?? image.immediateOpacity)
                        let previousMultiply = previous?.multiply ?? (image.colorMultiply ?? 0x00ff_ffff)
                        let previousAdd = previous?.add ?? (image.colorAdd ?? 0)
                        let previousDuration = previous?.duration ?? (image.opacityEndpoint?.duration ?? 0)
                        let alpha = values[0] == -1 ? previousAlpha : Int32(UInt8(clamping: values[0]))
                        let multiply = values[1] == -1 ? previousMultiply : min(0x00ff_ffff, max(0, values[1]))
                        let add = values[2] == -1 ? previousAdd : min(0x00ff_ffff, max(0, values[2]))
                        let changed = duration != previousDuration || alpha != previousAlpha ||
                            multiply != previousMultiply || add != previousAdd
                        image.title03ColorSceneState = true
                        if changed {
                            let rgbWasChanging = image.colorTransitionActive && image.colorTransitionChangesRGB != false
                            let rgbChanged = multiply != previousMultiply || add != previousAdd
                            image.colorRequest = (alpha, multiply, 0, duration, add)
                            image.colorMultiply = multiply
                            image.colorAdd = add
                            image.colorTransitionActive = duration > 0 && (rgbWasChanging || rgbChanged)
                            image.colorTransitionChangesRGB = image.colorTransitionActive
                            if duration == 0 {
                                image.immediateOpacity = UInt8(clamping: alpha)
                                image.opacityEndpoint = nil
                            } else {
                                let origin = image.presentedOpacity
                                image.immediateOpacity = origin
                                let target = UInt8(clamping: alpha)
                                image.opacityEndpoint = origin == target ? nil : (target, duration, duration, 0)
                            }
                        } else if image.colorRequest == nil {
                            image.colorRequest = (alpha, multiply, 0, duration, add)
                        }
                    }
                } else {
                    // Shared-series path: four or five image operands include repeat count.
                    let add: Int32 = values.count == 5 ? values[4] : 0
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
                }
                candidate.images[handle] = image
            }
            if !title03ImageColor, values[0] != -1, values[3] >= 0,
               var image = candidate.images[handle] {
                // Shared-series image `col` alpha behavior remains unchanged.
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
        // Third EXE FUN_0054933c calls FUN_0051ebf4 (object +0x20/+0x24); the fourth baseline
        // 0x68243c confirms the lower/upper ordering. Reversed ranges preserve prior values.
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
        if candidate.unknownSavedButtonText.contains(handle) {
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
                    // FUN_0055be38 writes mask dwords at object+0xd97/+0xd9b;
                    // the copied scene begins at object+0x304 (fixed +0xa93/+0xa97).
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
            // Message-scoped channel validation and component propagation remain inferred for title 3.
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
                // FUN_005134a4 writes image+0xb22. Mapping this command and the scene offset remain inferred.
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
                // Third EXE FUN_0054933c calls FUN_0051e91c (object +0x2c); fourth 0x68215c
                // confirms that only blend indices 0...14 are stored.
                if (0..<15).contains(operands[0]) {
                    candidate.cameraBlendMode = operands[0]
                }
                action = "camera_blend_mode_candidate"
            } else if command == "tf" {
                // Third EXE FUN_0054933c calls FUN_0051ec48 (object +0x28); fourth 0x682490
                // accepts filters 1 and 2 and maps other values to zero.
                candidate.cameraTextureFilter = (1...2).contains(operands[0]) ? UInt8(operands[0]) : 0
                candidate.cameraTextureFilterKnown = true
                action = "camera_texture_filter_candidate"
            } else {
                // Third EXE FUN_0054933c calls FUN_0051ec00 (mode +0x18, strength +0x1c);
                // fourth 0x682448 confirms the strength clamp.
                candidate.cameraMotion = (operands[0],min(200,max(0,operands[1])))
                action = "camera_motion_mode_candidate"
            }
            return action
        }
        if command == "bm" {
            // FUN_00555e1c opcode 0x6d62 calls FUN_00513068, storing
            // a full word at image+0x10f8 (scene candidate +0xdf4).
            candidate.images[handle]?.setNativeBlendMode(operands[0])
            action = "image_blend_mode_candidate"
            return action
        }
        if command == "alg2" || command == "alg" {
            // Third EXE FUN_0051467c stores words at image+0xd8f/+0xd93.
            // Its dispatcher has a ×50 path at 0x556c68 and a raw path at 0x556d58;
            // command spellings and scene offsets +0xa8b/+0xa8f remain inferred.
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
            // FUN_00555e1c opcode 0x6674 writes the low byte at
            // image+0x10fc (scene candidate +0xdf8), without a resource gate.
            candidate.images[handle]?.setNativeTextureFilter(operands[0])
            action = "image_texture_filter_candidate"
            return action
        }
        // Third EXE dispatches opcode 0x6d6d through FUN_0055be38 to FUN_0051c91c,
        // storing mode/strength at image+0x2bd/+0x2cf before the V5 scene copy window.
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
        if reset == 1 {
            filters.removeAll()
            if camera { candidate.cameraGeneratorFilterStates.removeAll() }
        }
        if filter.isEmpty {
            guard reset == 1 else {
                throw ResourceError.rejected("empty_generator_filter_without_reset_unverified")
            }
            if camera {
                candidate.cameraGeneratorFilterRequests = filters
                candidate.cameraGeneratorFilterStates.removeAll()
                action = "camera_generator_filter_empty_reset_candidate"
            } else if candidate.messages[handle] != nil {
                candidate.messages[handle]?.generatorFilterRequests = filters
                action = "message_generator_filter_empty_reset_candidate"
            } else {
                candidate.images[handle]?.generatorFilterRequests = filters
                candidate.images[handle]?.generatorFilterModeClock = nil
                action = "image_generator_filter_empty_reset_candidate"
            }
            return action
        }
        guard filters.count < 64 else { throw ResourceError.rejected("generator_filter_request_limit") }
        filters.append(filter)
        if camera {
            candidate.cameraGeneratorFilterRequests = filters
            var request = LegacyV5GeneratorStateCandidate.cameraFilterGeneratorRequest(
                filter, index: Int32(filters.count - 1))
            if var value = request {
                if value.arguments.first == 0 {
                    value.nativeOutputValues = [0, 0, 0]
                    request = value
                } else if value.arguments.first == 1 {
                    let table = candidate.tGeneratorRandomTable()
                    request = LegacyV5GeneratorStateCandidate.updatingTGeneratorOutputValues(
                        value, randomTable: table)
                }
            }
            candidate.cameraGeneratorFilterStates.append(request)
            action = "camera_generator_filter_request_candidate"
        } else if candidate.messages[handle] != nil {
            // 0x6b9394 selects the message receiver before the shared g2 dispatch.
            candidate.messages[handle]?.generatorFilterRequests = filters
            action = "message_generator_filter_request_candidate"
        } else {
            let previous = candidate.images[handle]?.generatorFilterRequests.last
            if filter == "mode" {
                if reset == 1 || previous != filter {
                    candidate.images[handle]?.generatorFilterModeClock = 1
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

    func setDrawOrder(to candidate: inout ScriptStorage, nativeCommandProfile: ScriptMachine.NativeCommandProfile) throws -> String {
        let entryScope = try candidate.requireTableScope()
        let action: String
        try arity(1)
        guard let handle = entryScope.first,
              entryScope.count == 1,
              candidate.buttonResources[handle] != nil || candidate.images[handle] != nil else {
            throw ResourceError.rejected("button_tab_requires_loaded_scope")
        }
        let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_button_tab_operand")
        guard let order = value.integer else { throw ResourceError.rejected("button_tab_requires_integer") }
        if candidate.images[handle] != nil {
            if nativeCommandProfile == .title03 {
                candidate.images[handle]?.nativeTabParameter = order
                action = "image_tab_scene_parameter_candidate"
                return action
            }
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
