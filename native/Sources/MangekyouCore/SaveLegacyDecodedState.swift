import Foundation

/// Fully parsed version-5 state from the third title. This validates the
/// ordered legacy sections without claiming that they have been applied to a
/// live ScriptMachine.
package struct SaveLegacyDecodedState {
    package struct ResumePosition {
        package let program: ScriptProgram
        package let index: Int
        package let anchor: ScriptLocation
        package let location: ScriptLocation
        package let routineState: UInt8
        package let remainingWait: Int32?
        package let clickInitial: Int32?
        package let stopLabel: String?
        let frames: [ScriptFrame]
    }

    package let state: Data
    package let thread: SaveLegacyThread
    package let reader: SaveLegacyReader
    package let statePrefix: SaveLegacyStatePrefix
    package let audioBanks: SaveLegacyAudioBank
    package let scenes: SaveLegacyScenePair
    package let graphicsKeys: SaveLegacyGraphicAndKeyState
    package let presentation: SaveLegacyPresentationState
    package let variables: SaveLegacyVariableArrays
    package let engine: SaveLegacyEngineState

    package init(slot: SaveLegacySlot, directChannelCount: Int, streamChannelCount: Int) throws {
        try self.init(state: slot.decodeState(), directChannelCount: directChannelCount,
                      streamChannelCount: streamChannelCount)
    }

    package init(state: Data, directChannelCount: Int, streamChannelCount: Int) throws {
        let thread = try SaveLegacyThread(state: state)
        let reader = try SaveLegacyReader(state: state, decodedOffset: thread.nextDecodedOffset)
        try self.init(state: state, thread: thread, reader: reader,
                      directChannelCount: directChannelCount, streamChannelCount: streamChannelCount)
    }

    package init(state: Data, thread: SaveLegacyThread, reader: SaveLegacyReader,
                 directChannelCount: Int, streamChannelCount: Int) throws {
        let statePrefix = try SaveLegacyStatePrefix(state: state, after: reader)
        let audioBanks = try SaveLegacyAudioBank(state: state, after: statePrefix,
                                                 directCount: directChannelCount,
                                                 streamCount: streamChannelCount)
        let scenes = try SaveLegacyScenePair(state: state, after: audioBanks)
        let graphicsKeys = try SaveLegacyGraphicAndKeyState(state: state, after: scenes)
        let presentation = try SaveLegacyPresentationState(state: state, after: graphicsKeys)
        let variables = try SaveLegacyVariableArrays(state: state, after: presentation)
        let engine = try SaveLegacyEngineState(state: state, after: variables)
        guard engine.nextDecodedOffset == state.count else {
            throw ResourceError.rejected("legacy_state_not_consumed_exactly")
        }

        self.state = state
        self.thread = thread
        self.reader = reader
        self.statePrefix = statePrefix
        self.audioBanks = audioBanks
        self.scenes = scenes
        self.graphicsKeys = graphicsKeys
        self.presentation = presentation
        self.variables = variables
        self.engine = engine
    }

    /// Replace only the thread and reader prefix; retain every following v5
    /// state section byte-for-byte, then reparse the complete result with the
    /// donor's sound-channel counts before returning it.
    package func replacingThreadAndReader(thread threadBytes: Data,
                                          reader readerBytes: Data) throws -> SaveLegacyDecodedState {
        guard state.count <= SaveEnvelope.maxFileBytes,
              (0...state.count).contains(reader.nextDecodedOffset),
              threadBytes.count <= SaveEnvelope.maxFileBytes,
              readerBytes.count <= SaveEnvelope.maxFileBytes - threadBytes.count else {
            throw ResourceError.rejected("legacy_state_prefix_replacement_bounds")
        }
        let decodedThread = try SaveLegacyThread(state: threadBytes)
        let combinedPrefix = threadBytes + readerBytes
        let decodedReader = try SaveLegacyReader(state: combinedPrefix,
                                                 decodedOffset: decodedThread.nextDecodedOffset)
        guard decodedThread.nextDecodedOffset == threadBytes.count,
              decodedReader.nextDecodedOffset == combinedPrefix.count else {
            throw ResourceError.rejected("legacy_state_prefix_replacement_boundary")
        }
        let tail = Data(state[reader.nextDecodedOffset...])
        guard tail.count <= SaveEnvelope.maxFileBytes - combinedPrefix.count else {
            throw ResourceError.rejected("legacy_state_prefix_replacement_size_limit")
        }
        var rebuilt = combinedPrefix
        rebuilt.append(tail)
        let result = try SaveLegacyDecodedState(state: rebuilt, thread: decodedThread, reader: decodedReader,
            directChannelCount: audioBanks.directChannels.count,
            streamChannelCount: audioBanks.streamChannels.count)
        let rebuiltTailStart = result.reader.nextDecodedOffset
        guard Data(result.state[rebuiltTailStart...]) == tail else {
            throw ResourceError.rejected("legacy_state_suffix_preservation_mismatch")
        }
        return result
    }

    /// Match saved call returns, active branches and the reader to pinned scripts.
    package func resolveResumePosition(repository: inout ScriptRepository) throws -> ResumePosition {
        try SaveLegacyThreadReaderRestoreContext(state: state, thread: thread, reader: reader)
            .resolveResumePosition(repository: &repository)
    }

}

extension SaveLegacyDecodedState {
    /// Return a hash-only view of root scene string references and global CalVal identities.
    /// This is diagnostic metadata; it does not apply or reconstruct the saved scene.
    package func inspectionIdentityDigestJSON() throws -> Data {
        func reference(_ value: SaveReaderCursor.Reference, includeIdentifier: Bool = false) throws -> [String: Any] {
            let bytes = try value.verifiedBytes(in: state)
            var result: [String: Any] = [
                "decodedOffset": value.decodedOffset,
                "length": value.length,
                "rangeSHA256": bytes.sha256Hex,
            ]
            if includeIdentifier {
                let text = try value.cp932Text(in: state)
                result["identifierSHA256"] = Data(asciiLower(text).utf8).sha256Hex
            }
            return result
        }

        func scene(_ value: SaveLegacyScenePair.Scene, holder: String, index: Int) throws -> [String: Any] {
            var names: [[String: Any]] = []
            for (slot, field) in value.names.enumerated() where field.length > 0 {
                var digest = try reference(field, includeIdentifier: true)
                digest["slot"] = slot
                names.append(digest)
            }
            var inlineInputs: [[String: Any]] = []
            for (slot, field) in value.inlineInputs.enumerated() where field.length > 0 {
                var digest = try reference(field, includeIdentifier: true)
                digest["slot"] = slot
                inlineInputs.append(digest)
            }
            var captures: [[String: Any]] = []
            for (slot, record) in value.capturedImages.enumerated() {
                guard let record else { continue }
                let payload = try reference(record.payload)
                var digest = try reference(record.name, includeIdentifier: true)
                digest["slot"] = slot
                digest["payload"] = payload
                captures.append(digest)
            }
            var layers: [[String: Any]] = []
            for (slot, record) in value.layerImages.enumerated()
                where record.name.length > 0 || record.payload.length > 0 {
                var digest = try reference(record.name, includeIdentifier: true)
                digest["slot"] = slot
                digest["payload"] = try reference(record.payload)
                layers.append(digest)
            }
            var layerNames: [[String: Any]] = []
            for (group, fields) in value.layerNameGroups.enumerated() {
                for (slot, field) in fields.enumerated() where field.length > 0 {
                    var digest = try reference(field, includeIdentifier: true)
                    digest["group"] = group
                    digest["slot"] = slot
                    layerNames.append(digest)
                }
            }
            let transitionRecords = try value.transitionRecords.enumerated().map { slot, field in
                var digest = try reference(field)
                digest["slot"] = slot
                return digest
            }
            let listedTransitionRecords = try value.listedTransitionRecords.prefix(256).enumerated().map { slot, field in
                var digest = try reference(field)
                digest["slot"] = slot
                return digest
            }
            var fixed = try reference(value.fixedRecord)
            fixed["recordKind"] = "fixed"
            return [
                "holder": holder,
                "index": index,
                "drawGate": Int(value.drawGate),
                "enableFlag": Int(value.enableFlag),
                "fixedRecord": fixed,
                "names": names,
                "inlineInputs": inlineInputs,
                "captures": captures,
                "layers": layers,
                "layerNames": layerNames,
                "layerFlags": try reference(value.layerFlags),
                "transitionList": value.transitionList.length > 0
                    ? try reference(value.transitionList, includeIdentifier: true) : NSNull(),
                "transitionRecords": transitionRecords,
                "listedTransitionRecords": listedTransitionRecords,
                "listedTransitionRecordsTruncated": value.listedTransitionRecords.count > 256,
            ]
        }

        let records = variables.globals.records
        var globalBindings: [[String: Any]] = []
        let allowedDescriptorTypes: Set<String> = ["img", "simg", "msg", "btn", "sbtn", "list", "table", "int", "str"]
        for (index, record) in records.prefix(4096).enumerated() {
            let name = try record.name.cp932Text(in: state)
            let descriptor = asciiLower(try record.descriptor.cp932Text(in: state))
            let objectValues: [SaveLegacyVariableArrays.Object]
            if case .objects(let objects) = record.values { objectValues = objects }
            else { objectValues = [] }
            let objectOwnerHashes = try objectValues.prefix(256).map { object in
                Data(asciiLower(try object.name.cp932Text(in: state)).utf8).sha256Hex
            }
            var objectSceneRecords: [[String: Any]] = []
            var objectSceneRecordsTruncated = false
            for (elementIndex, object) in objectValues.enumerated() {
                var payloadScenes: [(String, SaveLegacyScenePair.Scene)] = []
                switch object.payload {
                case .scene(let value): payloadScenes = [("scene", value)]
                case .message(let value): payloadScenes = [("message", value.scene)]
                case .button(let value, _): payloadScenes = [("buttonMessage", value.scene)]
                case .scrollBar(_, _, let values):
                    payloadScenes = values.enumerated().map { ("scrollBarScene_\($0.offset)", $0.element) }
                case .timer, .textItems, .theora, .file, nil: break
                }
                for (payloadType, payloadScene) in payloadScenes {
                    guard objectSceneRecords.count < 64 else {
                        objectSceneRecordsTruncated = true
                        break
                    }
                    var digest = try scene(payloadScene, holder: "CalVal.\(payloadType)", index: elementIndex)
                    digest["bindingKeySHA256"] = Data(asciiLower(name).utf8).sha256Hex
                    if objectOwnerHashes.indices.contains(elementIndex) {
                        digest["elementOwnerKeySHA256"] = objectOwnerHashes[elementIndex]
                    }
                    objectSceneRecords.append(digest)
                }
                if objectSceneRecordsTruncated { break }
            }
            globalBindings.append([
                "index": index,
                "kind": Int(record.kind),
                "rawObjectFlag": Int(record.rawObjectFlag),
                "bindingKeySHA256": Data(asciiLower(name).utf8).sha256Hex,
                "nameRangeSHA256": try record.name.verifiedBytes(in: state).sha256Hex,
                "descriptorType": allowedDescriptorTypes.contains(descriptor) ? descriptor : "other",
                "descriptorRangeSHA256": try record.descriptor.verifiedBytes(in: state).sha256Hex,
                "dimensions": record.dimensions.map(Int.init),
                "objectCount": objectValues.count,
                "elementOwnerKeySHA256s": objectOwnerHashes,
                "elementOwnerKeysTruncated": objectValues.count > 256,
                "elementSceneRecords": objectSceneRecords,
                "elementSceneRecordsTruncated": objectSceneRecordsTruncated,
            ])
        }
        var routineScopeIdentities: [[String: Any]] = []
        var nativeSceneScopeTagCounts = ["scsr": 0, "csr": 0]
        let nativeSceneScopeTagHashes = [
            Data("scsr".utf8).sha256Hex: "scsr",
            Data("csr".utf8).sha256Hex: "csr",
        ]
        for (routineIndex, routine) in thread.routines.enumerated() {
            var entries: [[String: Any]] = []
            for (scopeSlot, field) in routine.scope.enumerated() where field.length > 0 {
                let bytes = try field.verifiedBytes(in: state)
                let identifier = try? field.cp932Text(in: state)
                let identifierHash = identifier.map { Data(asciiLower($0).utf8).sha256Hex }
                if let identifierHash, let nativeTag = nativeSceneScopeTagHashes[identifierHash] {
                    nativeSceneScopeTagCounts[nativeTag, default: 0] += 1
                }
                entries.append([
                    "scopeSlot": scopeSlot,
                    "length": field.length,
                    "rangeSHA256": bytes.sha256Hex,
                    "identifierSHA256": identifierHash as Any? ?? NSNull(),
                    "identifierStatus": identifier == nil ? "decode_error" : "verified",
                ])
            }
            if !entries.isEmpty {
                routineScopeIdentities.append(["routineIndex": routineIndex, "scopeEntries": entries])
            }
        }

        let rootScenes = try scenes.scenes.enumerated().map { index, value in
            try scene(value, holder: "scenePair", index: index)
        }
        let graphicsScene = try scene(graphicsKeys.graphics.scene, holder: "graphics", index: 0)
        let result: [String: Any] = [
            "status": "verified",
            "scope": "Hash-only scene, routine-scope, and CalVal identity metadata; no source strings or payload bytes, adoption or engine equivalence.",
            "decodedStateSHA256": state.sha256Hex,
            "sceneRecords": rootScenes + [graphicsScene],
            "routineScopeIdentities": routineScopeIdentities,
            "routineScopeIdentityCount": routineScopeIdentities.reduce(0) {
                $0 + (($1["scopeEntries"] as? [[String: Any]])?.count ?? 0)
            },
            "nativeSceneScopeTagCounts": nativeSceneScopeTagCounts,
            "globalBindingCount": records.count,
            "globalBindingsTruncated": records.count > 4096,
            "globalBindings": globalBindings,
        ]
        return try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
    }
}
