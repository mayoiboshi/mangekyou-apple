import Foundation

/// K07 and K14 use the same ordered sepia pipeline. Check the selected
/// raster, motion binding and descriptor slots independently.
package enum K07SepiaFilterProfile {
    package static let descriptor = K18SepiaFilterProfile.descriptor
    package static let containerSHA = "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11"
    private static let backgroundSHA = "3b74b276e8698facb3202735d90cc9fe69da9e1c6fbbf4893e3faf96d7af4ba9"
    private static let fieldSHA = "688d4a9e390f4838401dd39179f542053d67641ba98a570f7ef0cd456f21eaf0"
    private static let portraits: [String: (path: String, length: Int, nameSHA: String, priority: Int32)] = [
        "e1fdc2b44709b016457fb78a65d936cae26cdc5343f074f6133de4c6c84c0d80":
            ("data4.pack/立ち絵/もよか_中_巫女2鈴_003通常3.png", 283158,
             "bd98757c568e28d65e1e5d6aff6dc504b22353580b73ddd6534a02e9f3b9db83", 110),
        "9c820bd614d740a3cf66ff418694610f869d6a94f553404741c47555e7985845":
            ("data4.pack/立ち絵/蓮華_中_着物2_069悲しみ4.png", 352363,
             "1f8fe742eaa8b881eb5ec254d495c211eb256b347da10f94ce36b619379a528c", 100),
    ]

    private static func identity(_ source: ScriptLocation, path: String, sha: String, length: Int) -> Bool {
        source.sourceFile == path && source.sourceSHA256 == sha && source.rangeSHA256 == sha &&
            source.byteOffset == 0 && source.byteLength == length
    }

    package static func matchesRaster(_ source: ScriptLocation) -> Bool {
        if let pin = portraits[source.sourceSHA256] {
            return identity(source, path: pin.path, sha: source.sourceSHA256, length: pin.length)
        }
        return identity(source, path: "data3.pack/画像/bg/bg_神社境内夜.jpg", sha: backgroundSHA, length: 554805) ||
            identity(source, path: "data3.pack/画像/bg/bg_彼岸花畑幻.jpg", sha: fieldSHA, length: 553715)
    }

    package static func portraitPriority(for source: ScriptLocation) -> Int32? {
        guard matchesRaster(source) else { return nil }
        return portraits[source.sourceSHA256]?.priority
    }

    static func supportsGenerators(_ image: ScriptStorage.ImageObject) -> Bool {
        guard image.generatorFilterRequests.isEmpty else { return false }
        if image.generatorRequests.isEmpty { return true }
        // Both K14 layers retain slot 0 with mode 0. SaveVisualObjectEncoder
        // preserves this request's clock and emits zero for all three outputs.
        guard image.generatorRequests.count == 1, let request = image.generatorRequests[0],
              request.index == 0, request.arguments.count == 8 else { return false }
        return request.arguments[0] == 0
    }

    package static func matchesBackground(source: ScriptLocation?, member: Int32?,
                                         bindings: [Int32: ScriptLocation], filters: [Int32: String]) -> Bool {
        guard let source, member == 0, bindings.isEmpty, matchesRaster(source) else { return false }
        if source.sourceSHA256 == backgroundSHA { return filters == [0: descriptor] }
        // K14's standalone JPEG stores four identical, terminated descriptors.
        // The selected raster uses one pass, as in the four-slot chroma case.
        return source.sourceSHA256 == fieldSHA && filters.count == 4 &&
            (0..<4).allSatisfy { filters[Int32($0)] == descriptor + "\\" }
    }

    package static func binding(container: ScriptLocation?, member: Int32?, bindings: [Int32: ScriptLocation],
                                names: [Int32: String], filters: [Int32: String]) -> ScriptLocation? {
        guard let container, member == 0, bindings.count == 1, let bound = bindings[0],
              let pin = portraits[bound.sourceSHA256], matchesRaster(bound),
              names.count == 1, let name = names[0], Data(name.utf8).sha256Hex == pin.nameSHA,
              filters == [0: descriptor],
              identity(container, path: "data4.pack/立ち絵/motion/motion_basicset.b", sha: containerSHA, length: 34183)
        else { return nil }
        return bound
    }
}
