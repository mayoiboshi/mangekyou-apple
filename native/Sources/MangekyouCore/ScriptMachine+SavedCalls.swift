import Foundation

extension ScriptMachine {
    struct SavedCalculationContinuation: Encodable, Sendable {
        var steps: [ScriptTrace]
        let nextLocation: ScriptLocation?
        let stopReason: String
        var waitRemaining: Int32? = nil
        var simulatedSavedWaitTicks: Int32? = nil
        var pendingDrawCount: Int32? = nil
        var previewDraw: SavedDisplayDraw? = nil
        var sceneDraw: SavedDisplayDraw? = nil
        var frozenSceneDraw: SavedDisplayDraw? = nil
        var captureDraw: SavedDisplayDraw? = nil
        var textDraw: SavedDisplayDraw? = nil
        var omittedStepCount: Int? = nil
        struct InputCounts: Encodable, Sendable {
            let dialogueClicks: Int
            let autoWaitClicks: Int
            let movieClick: Bool
        }
        var consumedInput: InputCounts? = nil
        var decodedSoundRequestCount: Int? = nil
        var nextTableScope: [UInt64]? = nil
        var nextStopCallbackFrameDepth: Int? = nil
        var nextPendingClick: Bool? = nil
        var savedStopCallbackLabel: String? = nil
        struct EventWait: Encodable, Sendable {
            let kind: String
            let callbackLocation: ScriptLocation?
            let remainingReplayClicks: Int?
        }
        var eventWait: EventWait? = nil
        var eventFrame: SavedDisplayDraw? = nil
        var advancedEventFrame: SavedDisplayDraw? = nil
        var eventSampleTicks: Int32? = nil

        mutating func retainRecentSteps() {
            let limit = 256
            guard steps.count > limit else { return }
            omittedStepCount = (omittedStepCount ?? 0) + steps.count - limit
            steps = Array(steps.suffix(limit))
        }
    }

    static func stageSavedActiveControls(program: ScriptProgram, index: Int,
                                      blocks: [SaveReaderCursor.ControlBlock],
                                      returnLocations: [Int: ScriptLocation],
                                      storage: inout ScriptStorage, frameIndex: Int = 0) throws {
        guard program.ancestors.indices.contains(index) else {
            throw ResourceError.rejected("saved_active_control_stack_shape")
        }
        let starts = program.ancestors[index]
        guard !starts.isEmpty, starts.count == blocks.count, storage.frames.indices.contains(frameIndex) else {
            throw ResourceError.rejected("saved_active_control_stack_shape")
        }
        var plans: [Int: ScriptForPlan] = [:]
        var conditions: [Int: Int32] = [:]
        let records = program.document.records
        for (start, saved) in zip(starts, blocks) {
            guard let block = program.blocks[start], let position = returnLocations[saved.decodedOffset] else {
                throw ResourceError.rejected("saved_active_control_position_unavailable")
            }
            if block.family == "if", saved.rawState == 2 {
                let opening = records[start].location
                let expected = block.conditionalElse.map { index > $0 } == true ? "0" : "1"
                let expectedBytes = Data(expected.utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)] })
                let condition = saved.stringReferences[2]
                // The native if handler stores its evaluated condition text
                // before capturing the reader position at 0x6bb484–0x6bb4e0.
                guard block.conditionalShapeSupported, index != block.conditionalElse,
                      position.sourceSHA256 == opening.sourceSHA256,
                      position.sourceFile.utf8.elementsEqual(opening.sourceFile.utf8),
                      position.lineNumber == opening.lineNumber, position.byteOffset >= opening.byteOffset,
                      condition.length == expectedBytes.count, condition.sha256 == expectedBytes.sha256Hex else {
                    throw ResourceError.rejected("saved_active_if_position_or_condition_not_matched")
                }
                conditions[start] = expected == "1" ? 1 : 0
                continue
            }
            guard saved.rawState == 3, block.family == "for",
                  saved.matchesThreeFieldLoop(records[start].fields),
                  let body = ((start + 1)..<block.end).first(where: {
                      ![.bom, .layout, .label, .comment].contains(records[$0].kind)
                  }),
                  try program.saveCommandIndex(position) == body else {
                throw ResourceError.rejected("saved_active_loop_return_not_matched")
            }
            plans[start] = try ScriptForPlan(records[start].fields)
        }
        storage.frames[frameIndex].controls = starts
        storage.frames[frameIndex].ifConditions = conditions
        storage.frames[frameIndex].forPlans = plans
    }

    static func stageSavedFrameControls(program: ScriptProgram, index: Int, anchor: ScriptLocation,
                                        blocks: [SaveReaderCursor.ControlBlock], state: Data,
                                        repository: inout ScriptRepository?, storage: inout ScriptStorage,
                                        frameIndex: Int, slotHeaderVersion: Int32 = 10) throws {
        guard program.ancestors.indices.contains(index) else {
            throw ResourceError.rejected("saved_active_control_stack_shape")
        }
        // Fifth-game slots can carry an empty root frame descriptor even
        // when the pinned source position has no active control blocks.
        let hasEmptyRoot = slotHeaderVersion == 11 && frameIndex == 0 &&
            blocks.count == 1 && blocks[0].rawState == 1 &&
            blocks[0].rawValueAt38 == 0 && blocks[0].rawValueAt3C == 0 &&
            blocks[0].stringReferences.allSatisfy { $0.length == 0 }
        if blocks.isEmpty || hasEmptyRoot {
            guard program.ancestors[index].isEmpty else {
                throw ResourceError.rejected("saved_active_control_stack_shape")
            }
            return
        }
        guard var pinned = repository else {
            throw ResourceError.rejected("saved_active_control_position_unavailable")
        }
        var positions: [Int: ScriptLocation] = [:]
        for block in blocks {
            let (position, _, _, resolvedAnchor, _, _) = try SaveReaderCursor.routineReturnPosition(
                block, in: state, repository: &pinned, slotHeaderVersion: slotHeaderVersion)
            guard resolvedAnchor == anchor else {
                throw ResourceError.rejected("saved_active_control_anchor_not_matched")
            }
            positions[block.decodedOffset] = position
        }
        repository = pinned
        try stageSavedActiveControls(program: program, index: index, blocks: blocks,
            returnLocations: positions, storage: &storage, frameIndex: frameIndex)
    }

    // Reuse an expanded local-call context only when both saved locations map
    // unambiguously to exactly the same pinned source records.
    static func mapSavedPosition(_ saved: (program: ScriptProgram, index: Int, anchor: ScriptLocation),
                                 to context: ScriptProgram) throws -> (program: ScriptProgram, index: Int, anchor: ScriptLocation) {
        guard saved.program.document.records.indices.contains(saved.index) else {
            throw ResourceError.rejected("saved_expanded_position_unavailable")
        }
        let record = saved.program.document.records[saved.index]
        let matches = context.document.records.indices.filter {
            context.document.records[$0].kind == record.kind && context.document.records[$0].location == record.location
        }
        let anchors = context.document.records.filter { $0.kind == .label && $0.location == saved.anchor }
        guard matches.count == 1, anchors.count == 1 else {
            throw ResourceError.rejected("saved_expanded_position_ambiguous")
        }
        return (context, matches[0], saved.anchor)
    }

    static func savedCallUsesLocalContext(_ caller: ScriptProgram, returnIndex: Int) -> Bool {
        guard caller.document.records.indices.contains(returnIndex), returnIndex > 0 else { return false }
        let records = caller.document.records
        if records[returnIndex - 1].kind == .empty || records[returnIndex - 1].kind == .lineTag { return true }
        guard let callIndex = (0..<returnIndex).reversed().first(where: {
            ![.layout, .comment].contains(records[$0].kind)
        }), records[callIndex].command.map(asciiLower) == "sub" else { return false }
        let fields = records[callIndex].fields
        return fields.count == 1 || (fields.count > 1 && asciiLower(fields[1].raw) == "self") ||
            (fields.count > 2 && fields[1].raw.isEmpty)
    }

    static func stageSavedCall(callee: ScriptProgram, anchor: ScriptLocation,
                               caller: ScriptProgram, returnIndex: Int, catalog: ScriptModuleCatalog?,
                               locals: [Data: ScriptBinding] = [:], storage: inout ScriptStorage) throws {
        let records = caller.document.records
        if !storage.frames.isEmpty, storage.frames.count < 64, records.indices.contains(returnIndex),
           returnIndex > 0, records[returnIndex - 1].kind == .empty,
           caller.ancestors[returnIndex] == storage.frames.last?.controls,
           caller.ancestors[returnIndex - 1] == storage.frames.last?.controls,
           let prefix = storage.noWordLineText, prefix.hasPrefix("\\subp,@@") {
            let fields = prefix.split(separator: ",", omittingEmptySubsequences: false)
            let blankIndex = returnIndex - 1
            let internalLabel = caller.labelProgressAnchors[blankIndex].flatMap {
                records[$0].identifier
            }?.hasPrefix("!") == true
            guard fields.count == 2, !internalLabel else {
                throw ResourceError.rejected("saved_blank_call_prefix_not_matched")
            }
            let label = String(fields[1])
            let labelKey = Data(asciiLower(label).utf8)
            guard !storage.frames.contains(where: {
                $0.entryLabel.map { Data(asciiLower($0).utf8) == labelKey } ?? false
            }) else { throw ResourceError.rejected("saved_blank_call_prefix_recursive") }
            let target = try callee.label(label)
            guard callee.document.records[target].location == anchor,
                  let callerTarget = try? caller.label(label),
                  caller.document.records[callerTarget].location == anchor else {
                throw ResourceError.rejected("saved_blank_call_target_not_matched")
            }
            storage.frames.append(ScriptFrame(returnIndex: returnIndex, returnProgram: caller,
                                              entryLabel: label, locals: locals,
                                              completedLineReturnCandidate: true))
            return
        }
        guard !storage.frames.isEmpty, storage.frames.count < 64, records.indices.contains(returnIndex),
              caller.ancestors[returnIndex] == storage.frames.last?.controls,
              let callIndex = (0..<returnIndex).reversed().first(where: {
                  ![.layout, .comment].contains(records[$0].kind)
              }), caller.ancestors[callIndex] == storage.frames.last?.controls else {
            throw ResourceError.rejected("saved_call_site_not_matched")
        }
        let callRecord = records[callIndex]
        let label: String
        let arguments: [String]
        let objectArgumentExpressions: [String]
        let localSourceCall: Bool
        let moduleSourcePath: String?
        let completedLineReturnCandidate: Bool
        func savedStringOperand(_ raw: String, issue: String) throws -> String {
            switch try ScriptExpression.parse(raw) {
            case .string(let value):
                return value
            case .indexed(let name, .literal(let rawIndex)) where asciiLower(name) == "paramstr":
                guard let index = Int32(rawIndex), (0..<16).contains(index),
                      case .string(let value) = try storage.readIndexed(name, index),
                      value.utf8.count <= 4096 else {
                    throw ResourceError.rejected(issue)
                }
                return value
            default:
                throw ResourceError.rejected(issue)
            }
        }
        if callRecord.command.map(asciiLower) == "sub" {
            let fields = callRecord.fields
            guard (1...18).contains(fields.count), fields.allSatisfy({ $0.key == nil }) else {
                throw ResourceError.rejected("saved_call_site_not_matched")
            }
            let rawLabel = fields[0].raw
            label = rawLabel.hasPrefix("@@") ? rawLabel
                : try savedStringOperand(rawLabel, issue: "saved_call_target_not_matched")
            arguments = fields.dropFirst(2).map(\.raw)
            objectArgumentExpressions = arguments
            localSourceCall = fields.count == 1 || asciiLower(fields[1].raw) == "self" ||
                (fields.count > 2 && fields[1].raw.isEmpty)
            moduleSourcePath = localSourceCall ? nil : fields[1].raw
            completedLineReturnCandidate = false
        } else if callRecord.kind == .lineTag, let tag = callRecord.command {
            let key = Data(asciiLower("^" + tag).utf8)
            guard let rule = storage.replacementRules[key], rule.key.hasPrefix("^") else {
                throw ResourceError.rejected("saved_line_tag_replacement_unavailable")
            }
            let fields = rule.value.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            let packed = fields.count >= 3 && fields[0] == "\\subp" && fields[2].isEmpty
            let ordinary = (2...3).contains(fields.count) && fields[0] == "\\sub" &&
                ((fields.count == 3 && (fields[2].isEmpty || asciiLower(fields[2]) == "self")) ||
                 callRecord.fields.isEmpty)
            guard packed || ordinary else {
                throw ResourceError.rejected("saved_line_tag_replacement_outside_profile")
            }
            label = fields[1]
            if packed {
                var tail = Array(fields.dropFirst(3)) + callRecord.fields.map(\.raw)
                while tail.last == "" { tail.removeLast() }
                arguments = tail.isEmpty ? [] : [tail.joined(separator: ",")]
            } else {
                guard callRecord.fields.allSatisfy({ $0.key == nil }) else {
                    throw ResourceError.rejected("saved_line_tag_argument_outside_profile")
                }
                arguments = callRecord.fields.map(\.value)
            }
            objectArgumentExpressions = []
            localSourceCall = true
            moduleSourcePath = nil
            completedLineReturnCandidate = true
        } else {
            throw ResourceError.rejected("saved_call_site_not_matched")
        }
        guard let target = try? callee.label(label) else {
            throw ResourceError.rejected("saved_call_target_not_matched")
        }
        let entry = callee.document.records[target].location
        // AVG's expanded header supplies TOP before the scenario's MAIN anchor.
        let main = try? callee.label("@@MAIN")
        let headerEntry = callee.includesExpanded && asciiLower(label) == "@@top" &&
            asciiLower(entry.sourceFile).hasSuffix("/avg/header.s") &&
            main.map { target < $0 && callee.document.records[$0].location == anchor &&
                anchor.sourceFile == callee.document.source.relativePath } == true
        guard entry == anchor || headerEntry else {
            throw ResourceError.rejected("saved_call_target_not_matched")
        }
        let source = callee.document.source
        if localSourceCall {
            let sameRoot = caller.document.source.sha256 == source.sha256 &&
                caller.document.source.relativePath.utf8.elementsEqual(source.relativePath.utf8)
            let sharedEntry = (try? caller.label(label)).map {
                caller.document.records[$0].location == entry
            } ?? false
            guard sameRoot || sharedEntry else {
                throw ResourceError.rejected("saved_local_call_source_not_matched")
            }
        } else {
            guard let catalog, let moduleSourcePath,
                  let path = try? savedStringOperand(moduleSourcePath, issue: "saved_module_call_source_not_matched"),
                  let reference = try? catalog.resolve(path),
                  reference.sourceSHA256 == source.sha256,
                  reference.sourceFile.utf8.elementsEqual(source.relativePath.utf8) else {
                throw ResourceError.rejected("saved_module_call_source_not_matched")
            }
        }
        var integers = Array(repeating: Int32(0), count: 16)
        var strings = Array(repeating: "", count: 16)
        var objectNames: [Data: UInt64] = [:]
        var locals = locals
        let count = locals.removeValue(forKey: Data("paramcount".utf8))
        let ints = locals.removeValue(forKey: Data("paramint".utf8))
        let strs = locals.removeValue(forKey: Data("paramstr".utf8))
        if count != nil || ints != nil || strs != nil {
            guard let count, count.elements.count == 1,
                  case .integer(let savedCount) = count.first, savedCount == Int32(arguments.count),
                  let ints, ints.elements.count == 16, let strs, strs.elements.count == 16 else {
                throw ResourceError.rejected("saved_call_parameter_shape")
            }
            for slot in integers.indices {
                guard case .integer(let integer) = ints.elements[slot],
                      case .string(let string) = strs.elements[slot] else {
                    throw ResourceError.rejected("saved_call_parameter_type")
                }
                integers[slot] = integer
                strings[slot] = string
            }
        } else {
            for (slot, raw) in arguments.enumerated() where !raw.isEmpty {
                let expression = try ScriptExpression.parseCallArgument(raw)
                switch expression {
                case .literal, .string, .unary("-", .literal), .unary("+", .literal):
                    break
                default:
                    throw ResourceError.rejected("saved_call_argument_not_literal")
                }
                let value = try expression.evaluate(read: { _ in
                    throw ResourceError.rejected("saved_call_argument_not_literal")
                }, write: { _, _ in
                    throw ResourceError.rejected("saved_call_argument_not_literal")
                })
                switch value {
                case .integer(let integer):
                    integers[slot] = integer
                    strings[slot] = raw.hasPrefix("$") ? raw : String(integer)
                case .string(let string):
                    guard string.utf8.count <= 8192 else { throw ResourceError.rejected("call_string_parameter_limit") }
                    strings[slot] = string
                    integers[slot] = ScriptExpression.integerTextCache(string) ?? 0
                case .object:
                    throw ResourceError.rejected("saved_call_argument_not_literal")
                }
            }
        }
        let callerStorage = storage
        for (slot, raw) in objectArgumentExpressions.enumerated() where !raw.isEmpty {
            let expression = try ScriptExpression.parseCallArgument(raw)
            guard let value = try? expression.evaluate(read: { try callerStorage.read($0) },
                write: { _, _ in throw ResourceError.rejected("saved_call_argument_not_literal") },
                readIndexed: { try callerStorage.readIndexed($0, $1) }) else { continue }
            guard case .object(let handle) = value else { continue }
            guard storage.isAliasTarget(handle) else {
                throw ResourceError.rejected("saved_call_object_parameter_outside_profile")
            }
            let name: String
            switch expression {
            case .name(let identifier): name = identifier
            case .indexed where storage.messages[handle] != nil || storage.tables[handle] != nil:
                name = raw
            default: throw ResourceError.rejected("saved_call_object_parameter_expression_outside_profile")
            }
            let key = Data(asciiLower(name).utf8)
            guard strings[slot].utf8.elementsEqual(name.utf8), objectNames[key] == nil else {
                throw ResourceError.rejected("saved_call_object_parameter_identity_mismatch")
            }
            objectNames[key] = handle
        }
        storage.frames.append(ScriptFrame(returnIndex: callIndex + 1, returnProgram: caller,
                                          entryLabel: label, locals: locals, parameterCount: Int32(arguments.count),
                                          integerParameters: integers, objectParameterNames: objectNames,
                                          stringParameters: strings,
                                          completedLineReturnCandidate: completedLineReturnCandidate))
    }
}
