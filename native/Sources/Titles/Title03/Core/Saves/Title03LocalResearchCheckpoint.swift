import Foundation

/// Private CLI checkpoint container. It is not a V5 slot and is never admitted
/// by the normal save-slot inventory or publication path.
package enum Title03LocalResearchCheckpoint {
    package struct Location: Codable, Sendable {
        let sourceFile: String
        let sourceSHA256: String
        let byteOffset: Int
        let byteLength: Int
        let rangeSHA256: String
        let lineNumber: Int

        init(_ location: ScriptLocation) {
            sourceFile = location.sourceFile
            sourceSHA256 = location.sourceSHA256
            byteOffset = location.byteOffset
            byteLength = location.byteLength
            rangeSHA256 = location.rangeSHA256
            lineNumber = location.lineNumber
        }

        var scriptLocation: ScriptLocation {
            .init(sourceFile: sourceFile, sourceSHA256: sourceSHA256, byteOffset: byteOffset,
                  byteLength: byteLength, rangeSHA256: rangeSHA256, lineNumber: lineNumber)
        }
    }

    package struct AliasArrayEvidence: Codable, Sendable {
        let key: Data
        let declaration: Location
        let references: [String?]
    }

    package struct DialogueLogEntry: Codable, Sendable {
        let location: Location
        let speaker: String
        let text: String
        let voice: String
        let extra: String
        let integerFields: [Int32]

        init(_ entry: ScriptStorage.DialogueLogEntry) {
            location = Location(entry.location)
            speaker = entry.speaker
            text = entry.text
            voice = entry.voice
            extra = entry.extra
            integerFields = entry.integerFields
        }

        var storageEntry: ScriptStorage.DialogueLogEntry {
            .init(location: location.scriptLocation, speaker: speaker, text: text,
                  voice: voice, extra: extra, integerFields: integerFields)
        }
    }

    package struct StreamPlaybackIdentity: Codable, Sendable {
        let index: Int32
        let sourceSHA256: String
        let playbackStartStep: Int?
    }

    package struct Payload: Codable, Sendable {
        let thread: Data
        let reader: Data
        let indexedState: Data
        let threadSHA256: String
        let readerSHA256: String
        let indexedStateSHA256: String
        let directBank: Data?
        let directBankSHA256: String?
        let streamBank: Data?
        let streamBankSHA256: String?
        let directSoundCount: Int
        let streamSoundCount: Int
        let tGeneratorSeed: UInt32?
        let resumeLocation: Location
        let aliasArrayEvidence: [AliasArrayEvidence]
        let systemDataDecodedSHA256: String?
        let dialogueLogEntries: [DialogueLogEntry]?
        let dialogueLogBytes: Int?
        let streamPlaybackIdentities: [StreamPlaybackIdentity]?
        // Older local files omitted both masks. Keep the conservative defaults for them.
        package struct SystemLocks: Codable, Sendable {
            let standard: Int32
            let custom: Int32
        }
        let systemLocks: SystemLocks?
        let cameraState: CameraStateSnapshot?
        let unsupportedSections: [String]

        package init(thread: Data, reader: Data, indexedState: Data,
                     directBank: Data?, streamBank: Data?, directSoundCount: Int, streamSoundCount: Int,
                     tGeneratorSeed: UInt32?, resumeLocation: ScriptLocation,
                     aliasArrayEvidence: [AliasArrayEvidence],
                     systemDataDecodedSHA256: String?,
                     dialogueLogEntries: [DialogueLogEntry]? = nil,
                     dialogueLogBytes: Int? = nil,
                     streamPlaybackIdentities: [StreamPlaybackIdentity]? = nil,
                     systemLocks: SystemLocks? = nil,
                     cameraState: CameraStateSnapshot? = nil,
                     unsupportedSections: [String]) throws {
            guard thread.count <= 64 * 1024, reader.count <= 128 * 1024,
                  indexedState.count <= 16 * 1024 * 1024,
                  directBank == nil || directBank!.count <= 4 * 1024 * 1024,
                  streamBank == nil || streamBank!.count <= 8 * 1024 * 1024,
                  (0...16).contains(directSoundCount), (0...32).contains(streamSoundCount),
                  aliasArrayEvidence.count <= 64, dialogueLogEntries.map({ $0.count <= ScriptStorage.maximumDialogueLogEntries }) ?? true,
                  streamPlaybackIdentities.map({ $0.count <= 32 }) ?? true,
                  dialogueLogBytes.map({ (0...8 * 1024 * 1024).contains($0) }) ?? true,
                  unsupportedSections.count <= 64 else {
                throw ResourceError.rejected("title03_local_checkpoint_bounds")
            }
            self.thread = thread
            self.reader = reader
            self.indexedState = indexedState
            threadSHA256 = thread.sha256Hex
            readerSHA256 = reader.sha256Hex
            indexedStateSHA256 = indexedState.sha256Hex
            self.directBank = directBank
            directBankSHA256 = directBank?.sha256Hex
            self.streamBank = streamBank
            streamBankSHA256 = streamBank?.sha256Hex
            self.directSoundCount = directSoundCount
            self.streamSoundCount = streamSoundCount
            self.tGeneratorSeed = tGeneratorSeed
            self.resumeLocation = Location(resumeLocation)
            self.aliasArrayEvidence = aliasArrayEvidence
            self.systemDataDecodedSHA256 = systemDataDecodedSHA256
            self.dialogueLogEntries = dialogueLogEntries
            self.dialogueLogBytes = dialogueLogBytes
            self.streamPlaybackIdentities = streamPlaybackIdentities
            self.systemLocks = systemLocks
            self.cameraState = cameraState
            self.unsupportedSections = unsupportedSections
            try cameraState?.validate()
        }

        package func validate() throws {
            guard thread.count <= 64 * 1024, reader.count <= 128 * 1024,
                  indexedState.count <= 16 * 1024 * 1024,
                  directBank == nil || directBank!.count <= 4 * 1024 * 1024,
                  streamBank == nil || streamBank!.count <= 8 * 1024 * 1024,
                  (0...16).contains(directSoundCount), (0...32).contains(streamSoundCount),
                  aliasArrayEvidence.count <= 64,
                  dialogueLogEntries.map({ $0.count <= ScriptStorage.maximumDialogueLogEntries }) ?? true,
                  streamPlaybackIdentities.map({ $0.count <= 32 }) ?? true,
                  dialogueLogBytes.map({ (0...8 * 1024 * 1024).contains($0) }) ?? true,
                  unsupportedSections.count <= 64,
                  thread.sha256Hex == threadSHA256, reader.sha256Hex == readerSHA256,
                  indexedState.sha256Hex == indexedStateSHA256,
                  indexedState.starts(with: thread + reader),
                  directBank?.sha256Hex == directBankSHA256,
                  streamBank?.sha256Hex == streamBankSHA256,
                  resumeLocation.byteOffset >= 0, resumeLocation.byteLength > 0,
                  resumeLocation.lineNumber > 0,
                  [resumeLocation.sourceSHA256, resumeLocation.rangeSHA256]
                    .allSatisfy(Title03LocalResearchCheckpoint.isSHA256),
                  systemDataDecodedSHA256.map(Title03LocalResearchCheckpoint.isSHA256) ?? true else {
                throw ResourceError.rejected("title03_local_checkpoint_identity_or_bounds")
            }
            try cameraState?.validate()
            for item in aliasArrayEvidence {
                guard (1...4096).contains(item.key.count), item.references.count == 1,
                      item.declaration.byteOffset >= 0, item.declaration.byteLength > 0,
                      item.declaration.lineNumber > 0,
                      Title03LocalResearchCheckpoint.isSHA256(item.declaration.sourceSHA256),
                      Title03LocalResearchCheckpoint.isSHA256(item.declaration.rangeSHA256) else {
                    throw ResourceError.rejected("title03_local_checkpoint_alias_evidence_bounds")
                }
            }
            // Preserve the full runtime history. The 256-entry window only limits log navigation.
            var historyBytes = 0
            for item in dialogueLogEntries ?? [] {
                historyBytes += item.speaker.utf8.count + item.text.utf8.count
                historyBytes += item.voice.utf8.count + item.extra.utf8.count
                guard item.location.byteOffset >= 0, item.location.byteLength > 0,
                      item.location.lineNumber > 0,
                      [item.location.sourceSHA256, item.location.rangeSHA256]
                        .allSatisfy(Title03LocalResearchCheckpoint.isSHA256),
                      item.speaker.utf8.count <= 8192, item.text.utf8.count <= 8192,
                      item.voice.utf8.count <= 8192, item.extra.utf8.count <= 8192,
                      item.integerFields.count <= 16 else {
                    throw ResourceError.rejected("title03_local_checkpoint_dialogue_log_bounds")
                }
            }
            guard (dialogueLogEntries == nil) == (dialogueLogBytes == nil),
                  historyBytes == (dialogueLogBytes ?? 0) else {
                throw ResourceError.rejected("title03_local_checkpoint_history_size_mismatch")
            }
            var streamIndices = Set<Int32>()
            for item in streamPlaybackIdentities ?? [] {
                guard (0..<32).contains(item.index), streamIndices.insert(item.index).inserted,
                      item.sourceSHA256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil,
                      item.playbackStartStep.map({ $0 >= 0 }) ?? true else {
                    throw ResourceError.rejected("title03_local_checkpoint_stream_identity_bounds")
                }
            }
        }
    }

    private struct Envelope: Codable {
        let magic: String
        let version: Int
        let payload: Data
        let payloadSHA256: String
    }

    static let magic = "MANGEKYOU-LOCAL-03"
    static let version = 1
    // SafeDirectory's atomic publisher caps individual files at 16 MiB.
    // Keep the envelope limit aligned so accepted checkpoints are publishable.
    package static let maximumBytes = 16 * 1024 * 1024

    package static func encode(_ payload: Payload) throws -> Data {
        try payload.validate()
        let bodyEncoder = JSONEncoder()
        bodyEncoder.outputFormatting = [.sortedKeys]
        let body = try bodyEncoder.encode(payload)
        let envelope = Envelope(magic: magic, version: version, payload: body, payloadSHA256: body.sha256Hex)
        let data = try JSONEncoder().encode(envelope)
        guard data.count <= maximumBytes else {
            throw ResourceError.rejected("title03_local_checkpoint_file_limit")
        }
        return data
    }

    package static func decode(_ data: Data) throws -> Payload {
        guard data.count <= maximumBytes else {
            throw ResourceError.rejected("title03_local_checkpoint_file_limit")
        }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.magic == magic, envelope.version == version,
              envelope.payload.count <= maximumBytes,
              envelope.payload.sha256Hex == envelope.payloadSHA256 else {
            throw ResourceError.rejected("title03_local_checkpoint_envelope_identity")
        }
        let payload = try JSONDecoder().decode(Payload.self, from: envelope.payload)
        try payload.validate()
        return payload
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil
    }
}
