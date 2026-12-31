import Foundation

extension ScriptMachine {
    /// Second-title include_route.s registers a pair of command prefixes
    /// with an inline route number and a pair of tail jumps. Resolve only
    /// the registered forms, retaining the caller's source and frame.
    mutating func applySecondRouteTag(_ step: inout ScriptStep, tag: String) throws -> Bool {
        let stem: String
        let target: String
        let numbered: Bool
        switch asciiLower(tag) {
        case "selectset1": (stem, target, numbered) = ("selectset", "@@!avg_selectsetcommand", true)
        case "branch1": (stem, target, numbered) = ("branch", "@@!avg_branchcommand", true)
        case "selectjmp": (stem, target, numbered) = ("selectjmp", "@@!avg_selectflagjmp", false)
        case "branchjmp": (stem, target, numbered) = ("branchjmp", "@@!avg_branchjmp", false)
        default: return false
        }
        let key = Data(("^" + stem).utf8)
        guard step.record.fields.isEmpty, let rule = step.storage.replacementRules[key] else {
            throw ResourceError.rejected("route_tag_registration_missing")
        }
        let opcode = numbered ? "sub" : "jmp"
        var fields = rule.value.components(separatedBy: ",")
        guard fields.count >= 3, asciiLower(fields.removeFirst()) == "\\" + opcode,
            asciiLower(fields[0]) == target, asciiLower(fields[1]) == "self"
        else {
            throw ResourceError.rejected("route_tag_expansion_outside_profile")
        }
        if numbered {
            guard fields.count == 4, asciiLower(fields[2]) == "selffilename", fields[3].isEmpty else {
                throw ResourceError.rejected("route_tag_argument_shape")
            }
            fields[3] = String(tag.dropFirst(stem.count))
        } else {
            if fields.count == 3 && fields[2].isEmpty { fields.removeLast() }
            guard fields.count == 2 else { throw ResourceError.rejected("route_jump_argument_shape") }
        }
        let original = step.record
        let operands = fields.map { ScriptField(raw: $0, key: nil, value: $0, location: original.location) }
        let record = ScriptRecord(
            kind: .command, command: opcode, identifier: nil,
            fields: operands, location: original.location, lineCount: original.lineCount)
        var expansion = ScriptStep(
            record: record, storage: step.storage, repository: step.repository,
            nextProgram: step.nextProgram, next: step.next)
        try callOrJump(&expansion, command: opcode)
        if numbered {
            expansion.storage.frames[expansion.storage.frames.count - 1].completedLineReturnCandidate = true
        }
        step.storage = expansion.storage
        step.repository = expansion.repository
        step.next = expansion.next
        step.nextProgram = expansion.nextProgram
        step.action = numbered ? "route_tag_call_candidate" : "route_tag_jump_candidate"
        return true
    }

    // The second title samples the pointer from ViewScroll, even if no
    // button event is delivered. Sample once per presented window frame.
    package var secondTitleViewTimerActive: Bool {
        guard storage.isTitle02, timerReturn == nil else { return false }
        let live = storage.timers.values.filter { $0.enabled && $0.callback != nil }
        return live.count == 1 && live[0].interval == 0 && live[0].callback?.label.lowercased() == "@@!viewscroll"
    }

    package mutating func updateSecondTitlePointer(x: Int32, y: Int32) {
        guard secondTitleViewTimerActive, (0..<1280).contains(x), (0..<720).contains(y) else { return }
        lastPointerPosition = (x, y)
        pointerPosition = (x, y)
    }

    mutating func queryMovieDecoder(_ step: inout ScriptStep) throws {
        // The second-title movie helper tests cfg.?md before the load call.
        // Use the installed configuration; missing data is not a skip request.
        try step.record.arity(0)
        guard try step.storage.requireTableScope() == [ScriptStorage.configHandle],
            let raw = try step.storage.configuration?.value(for: "MovieDecoder"),
            let decoder = ScriptExpression.integerTextCache(raw), (0...2).contains(decoder)
        else {
            throw ResourceError.rejected("movie_decoder_query_outside_profile")
        }
        step.storage.clearResultBindings()
        try step.storage.resultInteger(decoder)
        step.action = "config_movie_decoder_query_candidate"
    }

    /// inferred title-02: avg/imoscripter_chara.s:571 uses `?p4` and reads
    /// ResultInt[0..9] as x,y,depth,scaleX,scaleY,scaleZ,rotX,rotY,rotZ,priority.
    /// That is the operand order accepted by `p4` (placeExtended).
    mutating func queryExtendedPlacement(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard entryScope.count == 1, let handle = entryScope.first,
            let image = step.storage.images[handle]
        else {
            throw ResourceError.rejected("extended_position_query_requires_image_scope")
        }
        guard let placement = image.placement, placement.count == 3 else {
            throw ResourceError.rejected("image_position_requires_placement")
        }
        guard (step.storage.placementTransitions[handle]?.elapsed ?? 0) == 0 else {
            throw ResourceError.rejected("intermediate_motion_position_outside_profile")
        }
        let transform = image.transform
        let scale = transform?.scale ?? [100, 100, 100]
        let rotation = transform?.rotation ?? [0, 0, 0]
        guard scale.count == 3, rotation.count == 3 else {
            throw ResourceError.rejected("extended_position_query_shape")
        }
        step.storage.clearResultBindings()
        try step.storage.setConfigResultArray(
            [
                .integer(placement[0]), .integer(placement[1]), .integer(transform?.depth ?? 0),
                .integer(scale[0]), .integer(scale[1]), .integer(scale[2]),
                .integer(rotation[0]), .integer(rotation[1]), .integer(rotation[2]),
                .integer(placement[2]),
            ], string: false)
        step.action = "extended_image_position_query_candidate"
    }

    package var secondReadingHistory: [DialogueHistoryLine] {
        guard storage.isTitle02 else { return recentDialogueHistory }
        return storage.dialogueLogEntries.map { .init(speaker: $0.speaker, text: $0.text, voice: $0.voice) }
    }

    /// Resolve only voices referenced by this session's dialogue history.
    package func secondHistoryVoice(_ voice: String) throws -> (source: ScriptLocation, gain: Float) {
        let path = voice.replacingOccurrences(of: "\\", with: "/").lowercased()
        guard storage.isTitle02, path.hasPrefix("voice/"), path.hasSuffix(".ogg"),
            (try SafeDirectory.components(path)).count == 2,
            let line = secondReadingHistory.last(where: { $0.voice == voice }),
            var repository = repositoryForPreparation
        else {
            throw ResourceError.rejected("second_history_voice_binding")
        }
        let (entry, data) = try repository.readResource(path, byteLimit: 16 * 1024 * 1024)
        let source = entry.wholeFileLocation(byteLength: data.count)
        guard source.rangeSHA256 == data.sha256Hex else {
            throw ResourceError.rejected("second_history_voice_identity")
        }
        return (source, try secondHistoryGain(speaker: line.speaker))
    }

    func secondLabelReadFrame(in probe: LabelHistoryProbe) -> LabelHistoryProbe.Frame? {
        // A memory re-entry calls @@TOP from a dedicated replay wrapper.
        // Its public label is in header_replay.s, above the three caller
        // frames from the memory room. Match the entire path before using it.
        if let replay = probe.frames.first(where: { $0.depth == 3 }),
            replay.programSource.sourceFile == program.document.source.relativePath,
            replay.programSource.sourceSHA256 == program.document.source.sha256,
            replay.programSource.sourceFile.contains("/scenario/本編/"),
            replay.programSource.sourceFile.lowercased().hasSuffix("_replay01.s"),
            replay.eligibleLabel, replay.uniqueLabel, replay.logicalPathAvailable, replay.relativeLine == 1,
            let anchor = replay.nearestLabel, anchor.sourceFile == "data7.pack/avg/header_replay.s",
            anchor.sourceSHA256 == "147ebee4d550a4b7b11b6edcb4bb58eaa0a00a6144ca407f64557c1101a37abc",
            anchor.lineNumber == 6, replay.position.sourceSHA256 == anchor.sourceSHA256,
            replay.position.sourceFile == anchor.sourceFile, replay.position.lineNumber == 7,
            let caller = probe.frames.first(where: { $0.depth == 2 }),
            caller.programSource.sourceSHA256 == SecondTitleProfile.memorySHA,
            caller.position.sourceSHA256 == "b84abf1e1b14ccc573368a6e8fd32dc125ea36e0fd066cd83b0c17c7cec70359",
            caller.position.lineNumber == 134,
            probe.frames.contains(where: {
                $0.depth == 1 && $0.position.sourceSHA256 == caller.position.sourceSHA256
                    && $0.position.lineNumber == 121
            }),
            probe.frames.contains(where: {
                $0.depth == 0 && $0.position.sourceSHA256 == SecondTitleProfile.memorySHA
                    && $0.position.lineNumber == 47
            })
        {
            return replay
        }
        // On a title 02 branch transfer the public Top entry is in the
        // included AVG header. Its line 7 runs the previously registered
        // blank-line callback before the chapter's own Main label.
        guard let root = probe.frames.last, root.depth == 0,
            root.programSource.sourceFile == program.document.source.relativePath,
            root.programSource.sourceSHA256 == program.document.source.sha256,
            root.programSource.sourceFile.contains("/scenario/本編/"),
            root.eligibleLabel, root.uniqueLabel, root.logicalPathAvailable,
            let anchor = root.nearestLabel, anchor.sourceFile == "data7.pack/avg/header.s",
            anchor.sourceSHA256 == "c80a9f0c6ec79ed0cd27d12a5bbb51c2d82176bab0ed984cbcf5dbde69761a8a",
            anchor.lineNumber == 6, root.position.sourceFile == anchor.sourceFile,
            root.position.sourceSHA256 == anchor.sourceSHA256, root.position.lineNumber == 7,
            root.relativeLine == 1
        else { return nil }
        return root
    }
}
