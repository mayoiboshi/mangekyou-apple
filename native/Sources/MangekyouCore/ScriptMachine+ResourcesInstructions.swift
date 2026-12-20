import Foundation

extension ScriptMachine {
    mutating func loadBarResources(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(4)
        guard entryScope.count == 1,
              let handle = entryScope.first, step.storage.bars[handle] != nil,
              var activeRepository = step.repository, let imageLoader else {
            throw ResourceError.rejected("bar_load_requires_single_scope_and_catalog")
        }
        defer { step.repository = activeRepository }
        func barOperand(_ slot: Int) throws -> ScriptValue {
            let raw = try record.field(slot)
            if slot < 3, raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .string("")
            }
            return try ScriptExpression.parse(raw).readOnly(in: step.storage, rejectingMutation: "mutating_bar_operand")
        }
        let values = try (0..<4).map { try barOperand($0) }
        guard case .string(let first) = values[0],
              case .string(let second) = values[1], !second.isEmpty,
              case .string(let third) = values[2], let mode = values[3].integer,
              (mode == 0 && first.isEmpty && !third.isEmpty) ||
                (mode == 0 && !first.isEmpty && third.isEmpty) ||
                (mode == 1 && !first.isEmpty && third.isEmpty) else {
            throw ResourceError.rejected("bar_load_shape_outside_profile")
        }
        var references: [ScriptLocation?] = [nil, nil, nil]
        var hitTrackSize: SIMD2<Int32>?
        for (index, path) in [first, second, third].enumerated() where !path.isEmpty {
            let logical = try activeRepository.catalog.resourcePath(path, currentSourceFile: record.location.sourceFile)
            let (reference, data) = try activeRepository.readResource(logical)
            let (width, height, _) = try imageLoader(data)
            guard (1...8192).contains(width), (1...8192).contains(height) else {
                throw ResourceError.rejected("bar_resource_dimensions")
            }
            if index == 1, let trackWidth = Int32(exactly: width), let trackHeight = Int32(exactly: height) {
                hitTrackSize = SIMD2(trackWidth, trackHeight)
            }
            references[index] = ScriptLocation(sourceFile: reference.sourceFile, sourceSHA256: reference.sourceSHA256,
                byteOffset: 0, byteLength: data.count, rangeSHA256: data.sha256Hex, lineNumber: 1)
        }
        var bar = ScriptStorage.BarObject(resources: references, resourceLoadMode: mode)
        bar.hitTrackSize = hitTrackSize
        step.storage.bars[handle] = bar
        step.action = "bar_resources_loaded_candidate"
    }

    mutating func queryResource(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(1)
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_resource_exists_operand")
        guard case .string(let path) = value, let catalog = step.repository?.catalog else {
            throw ResourceError.rejected("resource_exists_requires_path_and_catalog")
        }
        // 0x6b1411 leaves the result clear if the resolved filename is empty.
        let found = path.isEmpty ? false : try catalog.resourceExists(path, currentSourceFile: record.location.sourceFile)
        step.storage.clearResultBindings()
        try step.storage.resultInteger(found ? 1 : 0)
        step.action = "resource_exists_snapshot_candidate"
    }

    package static let snowBasicSetDigest = "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11"

    mutating func loadBinding(_ step: inout ScriptStep, command: String) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(2)
        guard let handle = entryScope.first,
              entryScope.count == 1,
              var activeRepository = step.repository else {
            throw ResourceError.rejected("image_binding_requires_single_scope")
        }
        defer { step.repository = activeRepository }
        let imageBinding = command == "li" && step.storage.images[handle] != nil
        let messageBinding = command == "li" && step.storage.messages[handle] != nil
        let drawableBinding = imageBinding || messageBinding
        guard let container = step.storage.buttonResources[handle]
            ?? (imageBinding ? step.storage.images[handle]?.resource : nil)
            ?? (messageBinding ? step.storage.messages[handle]?.background : nil) else {
            throw ResourceError.rejected("button_image_binding_requires_loaded_scope")
        }
        func operand(_ slot: Int) throws -> ScriptValue {
            try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_button_operand_outside_profile")
        }
        // Snow's window buttons bind a lock icon at slot 6; the renderer
        // remains a separate, unverified consumer of this binding.
        let imageSlotLimit = Int32(clamping: max(5, step.storage.images[handle]?.memberCount ?? 0) - 1)
        let maximumBindingSlot: Int32 = command == "ls" ? 1 : (imageBinding ? imageSlotLimit : (messageBinding ? 4 : 6))
        guard let slot = try operand(0).integer,
              (0...maximumBindingSlot).contains(slot),
              case .string(let path) = try operand(1) else {
            throw ResourceError.rejected("button_image_binding_shape")
        }
        func bindImage(_ source: ScriptLocation?, named name: String?) {
            if messageBinding {
                step.storage.messages[handle]?.backgroundBoundImages[slot] = source
                step.storage.messages[handle]?.backgroundBoundImageNames[slot] = name
            } else if imageBinding {
                step.storage.images[handle]?.boundImages[slot] = source
                step.storage.images[handle]?.boundImageNames[slot] = name
                if slot == 0 {
                    step.storage.images[handle]?.snowBasicSetReleased =
                        source == nil && container.sourceSHA256 == Self.snowBasicSetDigest
                }
            } else {
                step.storage.buttonImages[handle, default: [:]][slot] = source
                step.storage.buttonImageNames[handle, default: [:]][slot] = name
            }
        }
        // Snow li (0x6f516c -> 0x6f53d0) passes both empty and "@"
        // through 0x5d29ec, clearing the live texture and recording "@".
        if drawableBinding, path.isEmpty || (imageBinding && slot == 0 &&
            container.sourceSHA256 == Self.snowBasicSetDigest && path == "@") {
            bindImage(nil, named: nil)
            step.action = messageBinding ? "message_background_slot_release_candidate" : "image_slot_release_candidate"
            return
        }
        if command == "ls", path.isEmpty {
            // Snow clears the named sound slot for an empty source.
            step.storage.buttonSounds[handle]?.removeValue(forKey: slot)
            step.storage.buttonSoundNames[handle]?.removeValue(forKey: slot)
            step.action = "button_sound_slot_release_candidate"
            return
        }
        let saveImagePrefix = "$$$saveimage,"
        let saveImagePath = asciiLower(path)
        let saveButtonBinding = command == "li" && step.storage.buttons.contains(handle) &&
            asciiLower(container.sourceFile).hasSuffix("/script/saveload/button_data.b")
        if imageBinding || saveButtonBinding, saveImagePath.hasPrefix(saveImagePrefix) {
            guard slot == (imageBinding ? 0 : 2), saveImagePath.hasSuffix(".bmp"),
                  saveImagePath.count > saveImagePrefix.count + 4 else {
                throw ResourceError.rejected("save_thumbnail_binding_unavailable")
            }
            let key = Data(saveImagePath.dropFirst(saveImagePrefix.count).dropLast(4).utf8)
            guard let thumbnail = step.storage.sessionSaveThumbnails[key] else {
                guard imageBinding, step.storage.sessionSaveMetadata[key] != nil,
                      asciiLower(container.sourceFile).hasSuffix("/script/saveload/thumimage.b") else {
                    throw ResourceError.rejected("save_thumbnail_binding_unavailable")
                }
                step.storage.images[handle]?.boundImages.removeValue(forKey: slot)
                step.action = "session_save_thumbnail_embedded_placeholder"
                return
            }
            bindImage(thumbnail, named: path)
            step.resourceLocation = thumbnail
            step.action = imageBinding ? "session_save_thumbnail_bind_candidate" : "button_session_save_thumbnail_bind_candidate"
            return
        }
        if command == "li", let range = try imageMemberLookup?(container, path) {
            let member = ScriptLocation(sourceFile: container.sourceFile,sourceSHA256: container.sourceSHA256,
                byteOffset: range.offset,byteLength: range.length,rangeSHA256: range.sha256,lineNumber: 1)
            step.resourceLocation = member
            bindImage(member, named: path)
            if messageBinding {
                step.action = "message_background_container_slot_bind_candidate"
            } else if imageBinding {
                step.action = "image_container_slot_bind_candidate"
            } else {
                step.action = "button_container_image_bind_candidate"
            }
            return
        }
        let catalog = activeRepository.catalog
        let logical = try (command == "ls" || drawableBinding) && path.hasPrefix("..")
            ? catalog.relativeResourcePath(path,currentSourceFile: record.location.sourceFile)
            : catalog.resourcePath(path,currentSourceFile: record.location.sourceFile)
        let reference: ScriptModuleReference
        let data: Data
        do {
            (reference, data) = try activeRepository.readResource(logical)
        } catch {
            let operation = command == "li" ? "li_resource_read_failed" : "button_resource_read_failed"
            throw ResourceError.rejected("\(operation):\(String(describing: error))")
        }
        if command == "li" {
            guard let imageLoader else { throw ResourceError.rejected("image_object_decoder_required") }
            do {
                _ = try imageLoader(data)
            } catch {
                throw ResourceError.rejected("li_image_decode_failed:\(String(describing: error))")
            }
        } else {
            do {
                try ScriptMovieHeader.validateButtonSound(data)
            } catch {
                throw ResourceError.rejected("button_sound_format_unsupported")
            }
        }
        let location = ScriptLocation(sourceFile: reference.sourceFile,sourceSHA256: reference.sourceSHA256,
            byteOffset: 0,byteLength: data.count,rangeSHA256: data.sha256Hex,lineNumber: 1)
        step.resourceLocation = location
        if command == "li" {
            bindImage(location, named: path)
            if messageBinding {
                step.action = "message_background_slot_bind_candidate"
            } else if imageBinding {
                step.action = "image_slot_bind_candidate"
            } else {
                step.action = "button_image_bind_candidate"
            }
        } else {
            step.storage.buttonSounds[handle,default: [:]][slot] = location
            step.storage.buttonSoundNames[handle,default: [:]][slot] = path
            step.action = "button_sound_bind_candidate"
        }
    }
}
