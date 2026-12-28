import Foundation

extension ScriptMachine {
    private struct VisualSaveImageEvidence: Encodable {
        struct Field: Encodable { let slot: Int32; let descriptor: String }
        struct Binding: Encodable { let slot: Int32; let source: ScriptLocation; let nameSHA256: String? }
        let id: UInt64
        let source: ScriptLocation?
        let bindings: [Binding]
        let filters: [Field]
        let generators: [String]
        let generatorModes: [Int32: Int32]
        let member: Int32?
        let placement: [Int32]?
        let enabled: Bool
        let drawable: Bool
        let sourceNameSHA256: String?
        let generatorClock: UInt32?
        let motionHundredths: Int64?
    }

    /// Exercise the V11 image validator and writer without publishing a slot.
    package mutating func researchVisualSaveDiscovery(bindingsOnly: Bool = false) -> Bool {
        guard saveWriteHeaderVersion == 11, liveSaveWait != nil else { return false }
        if bindingsOnly && researchVisualDiscoveryEvents >= 384 { return false }
        let selected = storage.images.filter {
            !$0.value.filterOverrides.isEmpty || !$0.value.generatorFilterRequests.isEmpty ||
                !$0.value.generatorRequests.isEmpty ||
                $0.value.boundImages.values.contains { $0.sourceFile.lowercased().hasSuffix(".ogv") } ||
                (bindingsOnly && $0.value.isTheoraResource)
        }.sorted { $0.key < $1.key }
        let images: [VisualSaveImageEvidence] = selected.map { id, image in
            .init(id: id, source: image.resource, bindings: image.boundImages.sorted { $0.key < $1.key }.map {
                .init(slot: $0.key, source: $0.value,
                      nameSHA256: image.boundImageNames[$0.key].map { Data($0.utf8).sha256Hex })
            }, filters: image.filterOverrides.sorted { $0.key < $1.key }.map {
                .init(slot: $0.key, descriptor: $0.value)
            }, generators: image.generatorFilterRequests,
            generatorModes: image.generatorRequests.compactMapValues { $0.arguments.first },
            member: image.selectedMember, placement: image.placement,
            enabled: image.enabled,
            drawable: image.isDrawable, sourceNameSHA256: image.resourceName.map { Data($0.utf8).sha256Hex },
            generatorClock: image.generatorFilterModeClock,
            motionHundredths: image.motionElapsedHundredths(at: storage.visualTicks))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let encoded = try? encoder.encode(images) else { return false }
        let fingerprint = encoded.sha256Hex
        guard fingerprint != researchVisualDiscoveryFingerprint else { return false }
        researchVisualDiscoveryFingerprint = fingerprint
        if bindingsOnly {
            struct Sample: Encodable {
                let status: String
                let story: ScriptLocation?
                let steps: Int
                let images: [VisualSaveImageEvidence]
            }
            let sample = Sample(status: "not_tested", story: researchCurrentStoryDialoguePosition,
                                steps: playbackStatus.steps, images: images)
            if let data = try? encoder.encode(sample) {
                FileHandle.standardError.write(Data("visual_binding_sample=".utf8) + data + Data([10]))
            }
            researchVisualDiscoveryEvents += 1
            return false
        }
        var issue: String?
        var failedImage: UInt64?
        do {
            guard selected.count <= 512 else { throw ResourceError.rejected("visual_discovery_image_limit") }
            for (id, image) in selected {
                failedImage = id
                if !image.filterOverrides.isEmpty {
                    // The bitmap validator depends on immutable resource and
                    // descriptor identities. Recheck each distinct binding.
                    var identity = Data()
                    if let source = image.resource { identity.append(try encoder.encode(source)) }
                    else { identity.append(Data("-".utf8)) }
                    for (slot, source) in image.boundImages.sorted(by: { $0.key < $1.key }) {
                        identity.append(Data("|\(slot):\(image.boundImageNames[slot] ?? "-")".utf8))
                        identity.append(try encoder.encode(source))
                    }
                    for (slot, descriptor) in image.filterOverrides.sorted(by: { $0.key < $1.key }) {
                        identity.append(Data("|\(slot):\(descriptor)".utf8))
                    }
                    identity.append(Data("|\(image.selectedMember ?? -1)|\(image.hasExtendedContainerMetadata)|\(image.isTheoraResource)|\(image.enabled)|\(image.isDrawable)|\(image.boundImageNames.count)".utf8))
                    let key = identity.sha256Hex
                    if !researchVisualDiscoveryFilterChecks.contains(key) {
                        guard let validator = saveImageFilterValidator else {
                            throw ResourceError.rejected("save_image_filter_rendering_unverified")
                        }
                        var single = storage
                        single.images = [id: image]
                        _ = try single.validateSavedImageFilters(validator, videoProfiles: researchVideoSaveProfiles,
                            resourceIdentity: saveImageResourceIdentityValidator)
                        if researchVisualDiscoveryFilterChecks.count < 4096 { researchVisualDiscoveryFilterChecks.insert(key) }
                    }
                }
                _ = try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: id, storage: storage,
                    repository: repositoryForPreparation, jpegEncoder: saveTextureJPEGEncoder,
                    researchVideoProfiles: researchVideoSaveProfiles, slotHeaderVersion: 11,
                    usesDefaultRandomTable: usesDefaultCameraRandomTable)
            }
            failedImage = nil
        } catch {
            issue = String(describing: error).prefix(1500).description
        }
        if researchVisualDiscoveryEvents < 128 || issue != nil {
            struct Evidence: Encodable {
                let status: String
                let story: ScriptLocation?
                let steps: Int
                let visualTick: Int64
                let fingerprint: String
                let failedImage: UInt64?
                let issue: String?
                let images: [VisualSaveImageEvidence]
            }
            let evidence = Evidence(status: issue == nil ? "verified" : "unsupported",
                story: researchCurrentStoryDialoguePosition, steps: playbackStatus.steps, visualTick: storage.visualTicks,
                fingerprint: fingerprint, failedImage: failedImage, issue: issue, images: images)
            if let data = try? encoder.encode(evidence) {
                FileHandle.standardError.write(Data("visual_save_discovery=".utf8) + data + Data([10]))
            }
            researchVisualDiscoveryEvents += 1
        }
        return issue != nil
    }
}
