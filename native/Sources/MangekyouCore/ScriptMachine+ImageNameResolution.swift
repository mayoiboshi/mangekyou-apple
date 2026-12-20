import Foundation

extension ScriptMachine {
    package struct ResearchImageNameResolution: Encodable {
        let handle: UInt64
        let requestedNameSHA256: String
        let requestedNameIsBare: Bool
        let source: ScriptLocation
        let loadSite: ScriptLocation?
        let loadResolvedFile: String?
        let loadResolvedSHA256: String?
        let loadMatchesSource: Bool?
        let currentResolvedFile: String?
        let currentResolvedSHA256: String?
        let currentMatchesSource: Bool?
    }

    /// Read-only provenance for the spelling used by an image load.
    package var researchImageNameResolutions: [ResearchImageNameResolution] {
        guard let catalog = repositoryForPreparation?.catalog else { return [] }
        let current = playbackStatus.currentLocation?.sourceFile
        return staticImageLayers.prefix(128).compactMap { layer in
            guard let image = storage.images[layer.id], let name = image.resourceName,
                  name.utf8.count <= 4096, let source = image.resource else { return nil }
            func resolved(_ owner: String?) -> (String, String, Bool)? {
                guard let owner, let path = try? catalog.resourcePath(name, currentSourceFile: owner),
                      let reference = try? catalog.resolve(path) else { return nil }
                let matches = source.byteOffset == 0 && source.rangeSHA256 == source.sourceSHA256 &&
                    reference.sourceFile.utf8.elementsEqual(source.sourceFile.utf8) &&
                    reference.sourceSHA256 == source.sourceSHA256
                return (reference.sourceFile, reference.sourceSHA256, matches)
            }
            let load = resolved(image.resourceLoadLocation?.sourceFile)
            let resume = resolved(current)
            return ResearchImageNameResolution(handle: layer.id, requestedNameSHA256: Data(name.utf8).sha256Hex,
                requestedNameIsBare: !name.contains("/") && !name.contains("\\"),
                source: source, loadSite: image.resourceLoadLocation,
                loadResolvedFile: load?.0, loadResolvedSHA256: load?.1, loadMatchesSource: load?.2,
                currentResolvedFile: resume?.0, currentResolvedSHA256: resume?.1, currentMatchesSource: resume?.2)
        }
    }
}
