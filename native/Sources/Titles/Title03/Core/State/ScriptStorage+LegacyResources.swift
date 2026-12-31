import Foundation

extension ScriptStorage {
    package func title03ButtonSoundNamesCandidate(handle: UInt64, catalog: ScriptModuleCatalog?,
                                                  repository: ScriptRepository?) throws -> [String] {
        let sounds = buttonSounds[handle] ?? [:]
        let names = buttonSoundNames[handle] ?? [:]
        guard Set(sounds.keys) == Set(names.keys), names.keys.allSatisfy({ (0..<32).contains($0) }) else {
            throw ResourceError.rejected("button_sound_name_mapping_incomplete")
        }
        var result = Array(repeating: "", count: 32)
        guard !names.isEmpty else { return result }
        guard let catalog else { throw ResourceError.rejected("button_sound_catalog_unavailable") }
        for (slot, rawName) in names {
            guard let location = sounds[slot], !rawName.isEmpty,
                  !location.sourceFile.isEmpty, location.byteLength > 0,
                  location.sourceSHA256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil,
                  location.rangeSHA256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil else {
                throw ResourceError.rejected("button_sound_resource_identity_unavailable")
            }
            let serializedName = buttonLegacySerializedSoundNames[handle]?[slot]
            let savedInputName = serializedName ?? rawName
            let inputPath = savedInputName.hasSuffix("@")
                ? String(savedInputName.dropLast()) : savedInputName
            let caller = buttonSoundNameSources[handle]?[slot]
            let resolution = try resolveTitle03LegacyResourcePath(inputPath,
                preferredSourceFile: caller, resource: location, catalog: catalog,
                repository: repository, requireSourceContext: serializedName != nil,
                noContextIssue: "button_sound_name_context_unavailable",
                ambiguityIssue: "button_sound_name_context_ambiguous",
                identityIssue: "button_sound_resource_identity_mismatch")
            let logicalPath = resolution.logicalPath
            let storedName: String
            if let serializedName {
                guard serializedName.hasSuffix("@"),
                      let repository else {
                    throw ResourceError.rejected("button_serialized_sound_name_unverifiable")
                }
                let serializedPath = String(serializedName.dropLast())
                let serializedResolution = try resolveTitle03LegacyResourcePath(serializedPath,
                    preferredSourceFile: resolution.sourceFile, resource: location,
                    catalog: catalog, repository: repository, requireSourceContext: true,
                    noContextIssue: "button_sound_name_context_unavailable",
                    ambiguityIssue: "button_sound_name_context_ambiguous",
                    identityIssue: "button_sound_resource_identity_mismatch")
                var soundRepository = repository
                let (serializedReference, data) = try soundRepository.readResource(serializedResolution.logicalPath)
                guard try ScriptModuleCatalog.key(serializedReference.logicalPath) ==
                        ScriptModuleCatalog.key(logicalPath),
                      serializedReference.sourceFile == location.sourceFile,
                      serializedReference.sourceSHA256 == location.sourceSHA256,
                      data.count == location.byteLength,
                      data.sha256Hex == location.rangeSHA256 else {
                    throw ResourceError.rejected("button_serialized_sound_resource_identity_mismatch")
                }
                storedName = serializedName
            } else {
                storedName = logicalPath + "@"
            }
            guard try encodeScriptCP932(storedName).count <= Int(UInt16.max),
                  !storedName.contains("\0") else {
                throw ResourceError.rejected("button_sound_name_bounds")
            }
            result[Int(slot)] = storedName
        }
        return result
    }

    package func title03ImageLayerCandidates(image: ImageObject, repository: ScriptRepository?,
                                             jpegEncoder: (@Sendable (Data) throws -> Data)?) throws ->
        [(name: String, payload: Data)] {
        let imageSlots = Set(image.boundImages.keys)
        let nameSlots = Set(image.boundImageNames.keys)
        guard imageSlots.isSubset(of: nameSlots),
              imageSlots.union(nameSlots).allSatisfy({ (0..<32).contains($0) }) else {
            throw ResourceError.rejected("image_layer_slot_name_mapping_incomplete")
        }
        var layers = Array(repeating: (name: "", payload: Data()), count: 32)
        for slot in nameSlots.sorted() {
            guard let name = image.boundImageNames[slot] else {
                throw ResourceError.rejected("image_layer_slot_name_missing")
            }
            guard !name.isEmpty || image.boundImages[slot] == nil else {
                throw ResourceError.rejected("image_layer_bitmap_without_name")
            }
            guard !name.isEmpty else { continue }
            if let location = image.boundImages[slot] {
                guard location.byteLength > 0 else {
                    throw ResourceError.rejected("image_layer_bitmap_length_unavailable")
                }
                layers[Int(slot)] = try SaveVisualObjectEncoder.encodeLegacyButtonLayerCandidate(
                    name: name, location: location, storage: self, repository: repository,
                    jpegEncoder: jpegEncoder)
            } else {
                guard !name.contains("\0"), try encodeScriptCP932(name).count <= Int(UInt16.max) else {
                    throw ResourceError.rejected("image_layer_name_bounds")
                }
                layers[Int(slot)] = (name, Data())
            }
        }
        return layers
    }
}
