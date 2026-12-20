import Foundation

extension ScriptMachine {
    mutating func loadBarResources(_ step: inout ScriptStep, command: String) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        let operandCount = command == "l" ? 3 : 4
        try record.arity(operandCount)
        guard entryScope.count == 1,
              let handle = entryScope.first, step.storage.bars[handle] != nil,
              var activeRepository = step.repository, let imageLoader else {
            throw ResourceError.rejected("bar_load_requires_single_scope_and_catalog")
        }
        defer { step.repository = activeRepository }
        func barOperand(_ slot: Int) throws -> ScriptValue {
            try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_bar_operand")
        }
        let values = try (0..<operandCount).map { try barOperand($0) }
        // The third-title l dispatch at 0x55c62e supplies no third image.
        let finalImage = command == "l" ? .string("") : values[2]
        guard case .string(let first) = values[0],
              case .string(let second) = values[1], !second.isEmpty,
              case .string(let third) = finalImage, let mode = values[operandCount - 1].integer,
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
        guard let container = step.storage.buttonResources[handle] ?? (imageBinding ? step.storage.images[handle]?.resource : nil) else {
            throw ResourceError.rejected("button_image_binding_requires_loaded_scope")
        }
        func operand(_ slot: Int) throws -> ScriptValue {
            try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_button_operand_outside_profile")
        }
        // The third-title li/ls handlers call 32-entry native setters.
        let maximumBindingSlot: Int32 = nativeCommandProfile == .title03 ? 31 :
            (command == "li" ? 4 : 1)
        guard let slot = try operand(0).integer,
              (0...maximumBindingSlot).contains(slot),
              case .string(let path) = try operand(1) else {
            throw ResourceError.rejected("button_image_binding_shape")
        }
        if imageBinding, path.isEmpty {
            step.storage.images[handle]?.boundImages.removeValue(forKey: slot)
            step.storage.images[handle]?.boundImageNames.removeValue(forKey: slot)
            step.action = "image_slot_release_candidate"
            return
        }
        let capturePrefix = "$$$gamethreadimagez,"
        let foldedCapturePath = asciiLower(path)
        if imageBinding, foldedCapturePath.hasPrefix(capturePrefix), foldedCapturePath.hasSuffix(".bmp"),
           let priority = UInt16(foldedCapturePath.dropFirst(capturePrefix.count).dropLast(4)) {
            // Title 3 dispatch at 0x57572d–0x5757cb renders the main game thread with the supplied priority.
            guard allowActiveSceneImageBindingCapture, step.storage.linkedPrimaryPlayMode == nil else {
                throw ResourceError.rejected("active_scene_image_binding_capture_required")
            }
            screenCaptureRequest = ScreenCaptureRequest(priority: Int32(priority), scene: .activeImageBinding,
                location: record.location, handle: handle, binding: .init(slot: slot, path: path))
            phase = .waitingForScreenCapture
            step.action = "active_scene_image_binding_capture_requested"
            return
        }
        let saveImagePrefix = "$$$saveimage,"
        if imageBinding, asciiLower(path).hasPrefix(saveImagePrefix) {
            let logical = asciiLower(path)
            guard slot == 0, logical.hasSuffix(".bmp"),
                  logical.count > saveImagePrefix.count + 4 else {
                throw ResourceError.rejected("save_thumbnail_binding_unavailable")
            }
            let key = Data(logical.dropFirst(saveImagePrefix.count).dropLast(4).utf8)
            guard let thumbnail = step.storage.sessionSaveThumbnails[key] else {
                guard step.storage.sessionSaveMetadata[key] != nil,
                      asciiLower(container.sourceFile).hasSuffix("/script/saveload/thumimage.b") else {
                    throw ResourceError.rejected("save_thumbnail_binding_unavailable")
                }
                step.storage.images[handle]?.boundImages.removeValue(forKey: slot)
                step.action = "session_save_thumbnail_embedded_placeholder"
                return
            }
            step.storage.images[handle]?.boundImages[slot] = thumbnail
            step.storage.images[handle]?.boundImageNames[slot] = path
            step.resourceLocation = thumbnail
            step.action = "session_save_thumbnail_bind_candidate"
            return
        }
        if command == "li", let range = try imageMemberLookup?(container, path) {
            let member = ScriptLocation(sourceFile: container.sourceFile,sourceSHA256: container.sourceSHA256,
                byteOffset: range.offset,byteLength: range.length,rangeSHA256: range.sha256,lineNumber: 1)
            step.resourceLocation = member
            if imageBinding {
                step.storage.images[handle]?.boundImages[slot] = member
                step.storage.images[handle]?.boundImageNames[slot] = path
                step.action = "image_container_slot_bind_candidate"
            } else {
                step.storage.buttonImages[handle,default: [:]][slot] = member
                step.storage.buttonImageNames[handle,default: [:]][slot] = path
                step.action = "button_container_image_bind_candidate"
            }
            return
        }
        let catalog = activeRepository.catalog
        let logical = try (command == "ls" || imageBinding) && path.hasPrefix("..")
            ? catalog.relativeResourcePath(path,currentSourceFile: record.location.sourceFile)
            : catalog.resourcePath(path,currentSourceFile: record.location.sourceFile)
        step.resourceRequestPath = logical
        let (reference, data) = try activeRepository.readResource(logical)
        if command == "li" {
            guard let imageLoader else { throw ResourceError.rejected("image_object_decoder_required") }
            _ = try imageLoader(data)
        } else {
            guard data.count >= 12, data.prefix(4) == Data("RIFF".utf8),
                  data[8..<12] == Data("WAVE".utf8) else {
                throw ResourceError.rejected("button_sound_requires_wave")
            }
        }
        let location = ScriptLocation(sourceFile: reference.sourceFile,sourceSHA256: reference.sourceSHA256,
            byteOffset: 0,byteLength: data.count,rangeSHA256: data.sha256Hex,lineNumber: 1)
        step.resourceLocation = location
        if imageBinding {
            step.storage.images[handle]?.boundImages[slot] = location
            step.storage.images[handle]?.boundImageNames[slot] = path
            step.action = "image_slot_bind_candidate"
        } else if command == "li" {
            step.storage.buttonImages[handle,default: [:]][slot] = location
            step.storage.buttonImageNames[handle,default: [:]][slot] = path
            step.action = "button_image_bind_candidate"
        } else {
            step.storage.buttonSounds[handle,default: [:]][slot] = location
            step.storage.buttonSoundNames[handle,default: [:]][slot] = path
            step.storage.buttonSoundNameSources[handle,default: [:]][slot] = record.location.sourceFile
            step.action = "button_sound_bind_candidate"
        }
    }
}
