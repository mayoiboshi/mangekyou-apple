import Foundation

extension ScriptMachine {
    mutating func loadBarResources(_ step: inout ScriptStep, configuration: Bool = false, firstLog: Bool = false) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(configuration || firstLog ? 3 : 4)
        guard entryScope.count == 1,
              let handle = entryScope.first, step.storage.bars[handle] != nil,
              var activeRepository = step.repository, let imageLoader else {
            throw ResourceError.rejected("bar_load_requires_single_scope_and_catalog")
        }
        defer { step.repository = activeRepository }
        func barOperand(_ slot: Int) throws -> ScriptValue {
            try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_bar_operand")
        }
        // The first two titles use l(knob, rail, 0); l2 adds a progress texture.
        var values = try record.fields.indices.map { try barOperand($0) }
        if firstLog {
            guard case .string(let thumb) = values[0], asciiLower(thumb) == "scroll_button.b",
                  case .string(let rail) = values[1], asciiLower(rail) == "scroll_bar_log.b",
                  values[2].integer == 1 else { throw ResourceError.rejected("first_log_scrollbar_shape") }
            values.insert(.string(""), at: 2)
        } else if configuration {
            guard case .string(let thumb) = values[0], asciiLower(thumb) == "scroll_button.b",
                  case .string(let rail) = values[1], ["scroll_bar_s.b", "scroll_bar.b"].contains(asciiLower(rail)),
                  values[2].integer == 0 else { throw ResourceError.rejected("first_configuration_bar_shape") }
            values.insert(.string(""), at: 2)
        }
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
        if configuration && step.storage.isTitle02 {
            guard references[0]?.sourceSHA256 == SecondTitleProfile.configKnobSHA,
                  let track = references[1], let width = SecondTitleProfile.configTracks[track.sourceSHA256],
                  hitTrackSize == SIMD2(width,32) else { throw ResourceError.rejected("second_slider_identity") }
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
        // inferred title-02: avg/imoscripter_image.s:332 binds rep0..3 on an
        // allocated image whose "file" was not set (no base resource loaded).
        // Layer binding on an image object does not require a base container.
        let imageBinding = command == "li" && step.storage.images[handle] != nil
        let container = step.storage.buttonResources[handle]
            ?? (imageBinding ? step.storage.images[handle]?.resource : nil)
        guard (step.storage.isTitle02 && imageBinding) || container != nil else {
            throw ResourceError.rejected("button_image_binding_requires_loaded_scope")
        }
        func operand(_ slot: Int) throws -> ScriptValue {
            try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_button_operand_outside_profile")
        }
        // The configuration voice controls bind their icon at slot 4;
        // retain a small bounded extension beyond the common 0...2 range.
        guard let slot = try operand(0).integer,
              (0...(command == "li" ? 4 : 1)).contains(slot),
              case .string(let path) = try operand(1) else {
            throw ResourceError.rejected("button_image_binding_shape")
        }
        if imageBinding, path.isEmpty || path == "@" {
            step.storage.images[handle]?.boundImages.removeValue(forKey: slot)
            step.storage.images[handle]?.boundImageNames.removeValue(forKey: slot)
            // A clear hides a container's embedded default. Title 02 also
            // clears unused, unbacked images, which have no default to hide.
            if container != nil { step.storage.images[handle]?.clearedBoundImages.insert(slot) }
            else { step.storage.images[handle]?.clearedBoundImages.remove(slot) }
            step.action = "image_slot_release_candidate"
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
                      asciiLower(container?.sourceFile ?? "").hasSuffix("/script/saveload/thumimage.b") else {
                    throw ResourceError.rejected("save_thumbnail_binding_unavailable")
                }
                step.storage.images[handle]?.boundImages.removeValue(forKey: slot)
                step.action = "session_save_thumbnail_embedded_placeholder"
                return
            }
            step.storage.images[handle]?.boundImages[slot] = thumbnail
            step.storage.images[handle]?.boundImageNames[slot] = path
            step.storage.images[handle]?.clearedBoundImages.remove(slot)
            step.resourceLocation = thumbnail
            step.action = "session_save_thumbnail_bind_candidate"
            return
        }
        if command == "li", let container, let range = try imageMemberLookup?(container, path) {
            let member = ScriptLocation(sourceFile: container.sourceFile,sourceSHA256: container.sourceSHA256,
                byteOffset: range.offset,byteLength: range.length,rangeSHA256: range.sha256,lineNumber: 1)
            step.resourceLocation = member
            if imageBinding {
                step.storage.images[handle]?.boundImages[slot] = member
                step.storage.images[handle]?.boundImageNames[slot] = path
                step.storage.images[handle]?.clearedBoundImages.remove(slot)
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
        step.researchResourceLogicalPath = logical
        let reference: ScriptModuleReference
        let data: Data
        do {
            (reference, data) = try activeRepository.readResource(logical)
        } catch {
            let operation = command == "li" ? "li_resource_read_failed" : "button_resource_read_failed"
            throw ResourceError.rejected("\(operation):\(String(describing: error))")
        }
        if command == "li" {
            // The native li branch (0x6f4500 -> 0x6f46e9) calls TImoPath.Get
            // with FileLoadEvent enabled (0x6f4746..0x6f4751). The callback records the resolved
            // filename before the slot is bound. Embedded members above have
            // no independently resolved file and do not enter this path.
            if allowImageFileLogCandidate {
                step.imageFileLogOutcome = try step.storage.recordImageFileLogCandidate(logical)
                if step.imageFileLogOutcome == .noMatch, firstImageFileLogNoMatchSnapshot == nil {
                    step.imageFileLogSnapshot = step.storage.fileLogPatternSnapshot()
                }
            }
            guard let imageLoader else { throw ResourceError.rejected("image_object_decoder_required") }
            do {
                _ = try imageLoader(data)
            } catch {
                throw ResourceError.rejected("li_image_decode_failed:\(String(describing: error))")
            }
        } else {
            let isWave = data.count >= 12 && data.prefix(4) == Data("RIFF".utf8) && data[8..<12] == Data("WAVE".utf8)
            let isVorbis = (try? ScriptMovieHeader.validateVorbis(data)) != nil
            guard isWave || isVorbis else {
                throw ResourceError.rejected("button_sound_requires_wave")
            }
        }
        let location = ScriptLocation(sourceFile: reference.sourceFile,sourceSHA256: reference.sourceSHA256,
            byteOffset: 0,byteLength: data.count,rangeSHA256: data.sha256Hex,lineNumber: 1)
        step.resourceLocation = location
        if imageBinding {
            step.storage.images[handle]?.boundImages[slot] = location
            step.storage.images[handle]?.boundImageNames[slot] = path
            step.storage.images[handle]?.clearedBoundImages.remove(slot)
            step.action = "image_slot_bind_candidate"
        } else if command == "li" {
            step.storage.buttonImages[handle,default: [:]][slot] = location
            step.storage.buttonImageNames[handle,default: [:]][slot] = path
            step.action = "button_image_bind_candidate"
        } else {
            step.storage.buttonSounds[handle,default: [:]][slot] = location
            step.storage.buttonSoundNames[handle,default: [:]][slot] = path
            step.action = "button_sound_bind_candidate"
        }
    }
}
