import Foundation

extension ScriptMachine {
    mutating func loadScopedValue(_ step: inout ScriptStep, command: String) throws {
        let loadScope = try step.storage.requireTableScope()
        let record = step.record
        if command == "l", isLinkedLogTask, usesFirstTitleWindow, record.location.sourceSHA256 == Self.firstLogLayout,
           record.location.lineNumber == 80 {
            return try loadBarResources(&step, firstLog: true)
        }
        if command == "l", loadScope.count == 1, let handle = loadScope.first,
           step.storage.bars[handle] != nil {
            let layout = record.location.sourceSHA256
            let line = record.location.lineNumber
            let first = usesFirstTitleWindow &&
                layout == "16e6ae4fc2330121cd86f3e15ca222fc4a9224747221b7e5ee9d81e5e9e4f487" &&
                [100,116,152,220,230,253,276,299,322].contains(line)
            let second = step.storage.isTitle02 && layout == SecondTitleProfile.configLayoutSHA &&
                [46,56,66,76,86,96,106,116,126].contains(line)
            if first || second { return try loadBarResources(&step, configuration: true) }
        }
        if command == "l", loadScope == [ScriptStorage.systemDataHandle] {
            guard record.fields.count <= 1 else { throw ResourceError.rejected("unsupported_command_arity") }
            var requested = ""
            if !record.fields.isEmpty, !(try record.field(0)).isEmpty { requested = try step.callLabel() }
            // Fifth-game 0x6dbacb uses the default file when the operand is empty.
            let name = requested.isEmpty ? "SystemData.dat" : requested
            if saveWriteHeaderVersion == 11, let target = systemDataSaveTarget {
                guard Data(asciiLower(name).utf8) == Data(asciiLower(target.name).utf8),
                      let directory = saveDirectory, let expected = target.sha256 else {
                    throw ResourceError.rejected("system_data_source_not_pinned")
                }
                let committed = try SaveTransaction.withRecoveredDirectory(directory) { _ in
                    let bytes = try directory.read(target.name, limit: SaveEnvelope.maxFileBytes)
                    guard bytes.sha256Hex == expected else {
                        throw ResourceError.rejected("system_data_changed_since_session_load")
                    }
                    return try SaveSystemData(data: bytes, headerTemplate: target.headerTemplate)
                }
                step.storage.readOnlySystemBank = .init(filename: target.name, bindings: try committed.scalarBindings(),
                    fileLog: committed.fileLog.values, labelLog: committed.labelLog.values)
            }
            try step.storage.reloadReadOnlySystemBank(named: name)
            try step.storage.resultInteger(1)
            step.action = "system_data_pinned_reload"
            return
        }
        if command == "?v", loadScope.count == 1,
           let handle = loadScope.first, ScriptStorage.isDirectSoundHandle(handle) {
            try record.arity(0)
            step.storage.clearResultBindings()
            try step.storage.resultInteger(step.storage.directSoundChannels[handle]?.volume ?? 256)
            step.action = "direct_sound_volume_query_candidate"
            return
        }
        if command == "?v", loadScope.count == 1,
           let handle = loadScope.first, let bar = step.storage.bars[handle] {
            try record.arity(0)
            step.storage.clearResultBindings()
            try step.storage.resultInteger(bar.value)
            step.action = "bar_value_query_candidate"
            return
        }
        let linkedLogLoad = loadScope == [ScriptStorage.temporaryDataHandle] && linkedLogJumpCheckpoints != nil
        var memoryStream: Data?
        if command == "l", loadScope == [ScriptStorage.memoryDataHandle] ||
            loadScope == [ScriptStorage.temporaryDataHandle] {
            try record.arity(1)
            let name = try step.callLabel()
            let key = Data(asciiLower(name).utf8)
            let usesMemory = loadScope == [ScriptStorage.memoryDataHandle]
            if linkedLogLoad {
                guard step.storage.selectsPrimaryScriptSource else {
                    throw ResourceError.rejected("linked_log_jump_requires_primary_target")
                }
                pendingMemoryCheckpointRestore = nil
                savedExecutionCandidate = nil
                saveResumeBoundary = nil
            }
            if usesMemory {
                if let snapshot = memoryCheckpoints[key] {
                    guard snapshot.failedPublication, allowPrimarySave, step.storage.linkedPrimaryPlayMode == nil else {
                        throw ResourceError.rejected("memory_checkpoint_restore_unsupported")
                    }
                    // A verified save that failed to publish has no stream to adopt.
                    step.storage.clearResultBindings()
                    try step.storage.resultInteger(0)
                    step.action = "memory_checkpoint_restore_publication_failed"
                    return
                }
                if let index = step.storage.serializedMemoryCheckpointIndex(named: name) {
                    memoryStream = step.storage.serializedMemoryCheckpoints[index].stream
                }
            } else if let checkpoint = (linkedLogJumpCheckpoints ?? logJumpCheckpoints).first(where: { $0.key == key }) {
                guard let stream = checkpoint.stream else {
                    throw ResourceError.rejected("temporary_checkpoint_restore_unsupported")
                }
                memoryStream = stream
            }
            if memoryStream == nil {
                // 0x6cc73e initializes the result to zero; only a successful restore sets it to one.
                step.storage.clearResultBindings()
                try step.storage.resultInteger(0)
                step.action = usesMemory ? "memory_checkpoint_restore_not_found" : "temporary_checkpoint_restore_not_found"
                return
            }
        }
        if command == "l", loadScope == [ScriptStorage.saveDataHandle] || memoryStream != nil {
            return try loadSlot(&step, memoryStream: memoryStream, loadScope: loadScope,
                                linkedLogLoad: linkedLogLoad)
        }
        if command == "l", loadScope.count == 1,
           let handle = loadScope.first, step.storage.timers[handle] != nil {
            guard (1...2).contains(record.fields.count) else {
                throw ResourceError.rejected("timer_callback_arity")
            }
            let label = try step.callLabel()
            let destination = try program.label(label)
            guard program.ancestors[destination].isEmpty else {
                throw ResourceError.rejected("timer_callback_inside_control_block")
            }
            // 0x6ac8b3 resolves the callback label and 0x6ac8e6 stores the optional argument.
            step.storage.timers[handle]?.callback = (program, destination, label)
            let argument = record.fields.count == 2 ? try step.callLabel(1) : ""
            step.storage.timers[handle]?.argument = argument
            step.action = "timer_callback_bind_candidate"
            return
        }
        if command == "?v", loadScope.count == 1,
           let stream = loadScope.first, ScriptStorage.isStreamHandle(stream) {
            try record.arity(0)
            // 0x6b537c reads the requested channel gain written by
            // 0x5a0882. Channel reset initializes it to 256.
            let volume = step.storage.soundChannels[stream]?.volume ?? 256
            step.storage.clearResultBindings()
            try step.storage.resultInteger(volume)
            step.action = "sound_volume_query_candidate"
            return
        }
        if command == "l", loadScope.count == 1,
           let handle = loadScope.first, ScriptStorage.isDirectSoundHandle(handle) {
            try record.arity(1)
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_direct_sound_operand")
            guard case .string(let path) = value, var activeRepository = step.repository else {
                throw ResourceError.rejected("direct_sound_load_shape_outside_profile")
            }
            defer { step.repository = activeRepository }
            let logical = try activeRepository.catalog.resourcePath(path, currentSourceFile: record.location.sourceFile)
            let (reference, data) = try activeRepository.readResource(logical)
            // Title 01 uWaveLoader dispatch (0x004e50b0) accepts both .wav (RIFF/WAVE at 0x4e4bc0)
            // and .ogg (OggS Vorbis at 0x4e1a60), used by Misc\Sys_Cancel.ogg on dsnd[12].
            let isWave = data.count >= 12 && data.prefix(4) == Data("RIFF".utf8) && data[8..<12] == Data("WAVE".utf8)
            let isOgg = data.count >= 4 && data.prefix(4) == Data("OggS".utf8)
            guard isWave || isOgg else {
                throw ResourceError.rejected("direct_sound_requires_wave")
            }
            if allowAudioFileLogCandidate {
                step.audioFileLogOutcome = try step.storage.recordImageFileLogCandidate(logical)
            }
            let location = ScriptLocation(sourceFile: reference.sourceFile, sourceSHA256: reference.sourceSHA256,
                byteOffset: 0, byteLength: data.count, rangeSHA256: data.sha256Hex, lineNumber: 1)
            if step.storage.directSoundChannels[handle]?.resource != location {
                // The selected script load dispatch passes type 2.
                step.storage.directSoundChannels[handle] = .init(resource: location,
                    resourceName: reference.logicalPath, volumeType: 2)
                step.storage.soundChannels.removeValue(forKey: handle)
            } else {
                // 0x59f83d writes the requested type before the
                // same-resource fast return at 0x59f87e.
                step.storage.directSoundChannels[handle]?.volumeType = 2
            }
            step.resourceLocation = location
            step.action = "direct_sound_resource_load_candidate"
            return
        }
        if command == "l", loadScope.count == 1,
           let stream = loadScope.first, ScriptStorage.isStreamHandle(stream) {
            try record.arity(1)
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_sound_operand_outside_profile")
            guard case .string(let path) = value else {
                throw ResourceError.rejected("sound_load_shape_outside_profile")
            }
            if path.isEmpty {
                step.storage.ensureStreamChannel(stream)
                step.storage.soundChannels[stream]?.resource = nil
                step.storage.soundChannels[stream]?.playing = false
                step.storage.soundChannels[stream]?.naturalCompletionStep = nil
                step.storage.soundChannels[stream]?.requestedSourceName = ""
                step.storage.soundChannels[stream]?.requestedSourceNameKnown = true
                step.storage.soundChannels[stream]?.probedDurationMilliseconds = nil
                step.storage.soundChannels[stream]?.seekRequest = nil
                step.storage.soundChannels[stream]?.volumeControlToken = nil
                step.storage.soundChannels[stream]?.panControlToken = nil
                step.action = "sound_resource_clear_candidate"
                return
            }
            guard var activeRepository = step.repository else {
                throw ResourceError.rejected("sound_load_shape_outside_profile")
            }
            defer { step.repository = activeRepository }
            let logical = try activeRepository.catalog.resourcePath(path,currentSourceFile: record.location.sourceFile)
            let (reference, data) = try activeRepository.readResource(logical)
            let location = try ScriptRepository.vorbisLocation(reference, data: data)
            if allowAudioFileLogCandidate {
                step.audioFileLogOutcome = try step.storage.recordImageFileLogCandidate(logical)
            }
            step.resourceLocation = location
            // The original load dispatch at 0x6b50cc takes the
            // channel index directly, without a script-side reset.
            step.storage.ensureStreamChannel(stream)
            step.storage.soundChannels[stream]?.resource = location
            step.storage.soundChannels[stream]?.naturalCompletionStep = nil
            step.storage.soundChannels[stream]?.requestedSourceName = path
            step.storage.soundChannels[stream]?.requestedSourceNameKnown = true
            step.storage.soundChannels[stream]?.probedDurationMilliseconds = nil
            step.storage.soundChannels[stream]?.seekRequest = nil
            step.storage.soundChannels[stream]?.volumeControlToken = nil
            step.storage.soundChannels[stream]?.panControlToken = nil
            step.action = "sound_resource_load_candidate"
            return
        }
        if command == "l", let handle = loadScope.first,
           loadScope.count == 1, step.storage.movies[handle] != nil {
            guard (1...3).contains(record.fields.count) else {
                throw ResourceError.rejected("theora_load_shape_outside_profile")
            }
            func operand(_ slot: Int) throws -> ScriptValue {
                try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_movie_operand_outside_profile")
            }
            let arg1 = record.fields.count >= 2 ? try operand(1).integer : nil
            let arg2 = record.fields.count >= 3 ? try operand(2).integer : nil
            let arg1Valid = record.fields.count < 2 || arg1 == 0 || arg1 == 1
            let arg2Valid = record.fields.count < 3 || arg2 != nil
            if step.storage.isTitle02 {
                // This edition uses the third operand only as a trailing zero.
                let defaultMode = record.location.lineNumber == 94 &&
                    record.location.sourceFile == "data7.pack/avg/avgsystem_movieobject.s" &&
                    record.location.sourceSHA256 == "75c23d29388cba4be2e4e8386d41a2901c0c3ba9584924731975a34d9b3c28ec"
                guard step.storage.movies[handle]?.initialized == true, arg1 == 1,
                      defaultMode ? arg2 == 0 : record.fields.count == 2 else {
                    throw ResourceError.rejected("theora_load_mode_outside_profile")
                }
            }
            guard var channel = step.storage.movies[handle],
                  case .string(let path) = try operand(0), arg1Valid, arg2Valid,
                  var activeRepository = step.repository else {
                throw ResourceError.rejected("theora_load_shape_outside_profile")
            }
            defer { step.repository = activeRepository }
            let logical = try activeRepository.catalog.resourcePath(path,currentSourceFile: record.location.sourceFile)
            let movie = try activeRepository.movieLocation(logical)
            step.resourceLocation = movie.location
            channel.initialized = true
            channel.resource = movie.location
            channel.resourceName = path
            channel.size = movie.size
            channel.naturalSize = movie.size
            channel.currentTimeTicks = 0
            channel.playing = false
            channel.loop = false
            channel.pendingLoop = false
            channel.remainingTicks = nil
            channel.durationTicks = nil
            channel.volume = 256
            channel.inputMask = 0xff
            channel.outputMask = 0xff
            channel.blendMode = 0
            channel.videoOnly = (arg1 ?? 0) == 0
            channel.field125 = (arg2 ?? 0) == 1
            step.storage.movies[handle] = channel
            step.action = "theora_resource_load_candidate"
            return
        }
        if command == "l", let handle = loadScope.first,
           loadScope.count == 1,
           step.storage.images[handle] != nil || step.storage.buttons.contains(handle) || step.storage.messages[handle] != nil {
            return try loadVisualResource(&step, handle: handle)
        }
        try loadOrQueryTable(&step, command: command)
    }

    private mutating func loadOrQueryTable(_ step: inout ScriptStep, command: String) throws {
        let record = step.record
        let handles = try step.storage.scopedTables()
        guard command == "l" ? record.fields.count == 1 : (1...2).contains(record.fields.count)
        else { throw ResourceError.rejected("unsupported_table_command_arity") }
        let operand = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_table_operand_outside_profile")
        guard case .string(let string) = operand else { throw ResourceError.rejected("table_operand_requires_string") }
        if command == "l" {
            guard var activeRepository = step.repository else { throw ResourceError.rejected("module_catalog_required") }
            defer { step.repository = activeRepository }
            let logical = try activeRepository.catalog.resourcePath(string,currentSourceFile: record.location.sourceFile)
            pendingModuleCandidates = try activeRepository.catalog.variants(for: logical)
            let (reference,data) = try activeRepository.readResource(logical)
            step.resourceLocation = ScriptLocation(sourceFile: reference.sourceFile,sourceSHA256: reference.sourceSHA256,
                byteOffset: 0,byteLength: data.count,rangeSHA256: data.sha256Hex,lineNumber: 1)
            for handle in handles {
                if step.storage.tables[handle] != nil { step.storage.tables[handle] = try ScriptTable(data: data,relativePath: reference.sourceFile,allowWideKeys: true) }
                else { step.storage.lists[handle] = try ScriptStringList(data: data,relativePath: reference.sourceFile) }
            }
            try step.storage.validate(); step.action = "load_table_candidate"
        } else {
            var defaultString = "", defaultInteger: Int32 = 0
            if record.fields.count == 2 {
                let raw = try record.field(1), expression = try ScriptExpression.parse(raw)
                let fallback = try expression.readOnly(in: step.storage, rejectingMutation: "mutating_table_default_outside_profile")
                switch fallback {
                case .string(let text):
                    defaultString = text
                    defaultInteger = ScriptExpression.integerTextCache(text) ?? 0
                case .integer(let value):
                    defaultString = raw.range(of: #"^\$[0-9A-Fa-f]{1,8}$"#,options: .regularExpression) != nil
                        ? raw : String(value)
                    defaultInteger = value
                case .object:
                    throw ResourceError.rejected("table_default_value_cache_unverified")
                }
            }
            for handle in handles {
                if let table = step.storage.tables[handle] {
                    let found = try table.value(for: string)
                    try step.storage.results(string: found ?? defaultString,
                        integer: found.flatMap(ScriptExpression.integerTextCache) ?? defaultInteger)
                } else {
                    guard let list = step.storage.lists[handle] else {
                        throw ResourceError.rejected("table_object_scope_required")
                    }
                    let found = try list.value(for: string, locale: listNameLocale)
                    try step.storage.results(string: found ?? defaultString,
                        integer: try found.map(ScriptStringList.integerCache) ?? defaultInteger)
                }
            }
            step.action = "query_table_candidate"
        }
    }
}
