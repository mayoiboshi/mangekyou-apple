import Foundation

/// The K07 shrine scene uses one ordered sepia descriptor on a background
/// and on slot zero of the character motion. The bound DPNG is a separate
/// resource and must be validated independently of its motion container.
package enum K07SepiaFilterProfile {
    package static let descriptor = K18SepiaFilterProfile.descriptor
    package static let containerSHA = "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11"
    private static let boundSHA = "e1fdc2b44709b016457fb78a65d936cae26cdc5343f074f6133de4c6c84c0d80"
    private static let backgroundSHA = "3b74b276e8698facb3202735d90cc9fe69da9e1c6fbbf4893e3faf96d7af4ba9"
    private static let bindingNameSHA = "bd98757c568e28d65e1e5d6aff6dc504b22353580b73ddd6534a02e9f3b9db83"

    private static func identity(_ source: ScriptLocation, path: String, sha: String, length: Int) -> Bool {
        source.sourceFile == path && source.sourceSHA256 == sha && source.rangeSHA256 == sha &&
            source.byteOffset == 0 && source.byteLength == length
    }

    package static func matchesRaster(_ source: ScriptLocation) -> Bool {
        identity(source, path: "data4.pack/立ち絵/もよか_中_巫女2鈴_003通常3.png", sha: boundSHA, length: 283158) ||
            identity(source, path: "data3.pack/画像/bg/bg_神社境内夜.jpg", sha: backgroundSHA, length: 554805)
    }

    package static func matchesBackground(source: ScriptLocation?, member: Int32?,
                                         bindings: [Int32: ScriptLocation], filters: [Int32: String]) -> Bool {
        guard let source, member == 0, bindings.isEmpty, filters == [0: descriptor] else { return false }
        return identity(source, path: "data3.pack/画像/bg/bg_神社境内夜.jpg", sha: backgroundSHA, length: 554805)
    }

    package static func binding(container: ScriptLocation?, member: Int32?, bindings: [Int32: ScriptLocation],
                                names: [Int32: String], filters: [Int32: String]) -> ScriptLocation? {
        guard let container, member == 0, bindings.count == 1, let bound = bindings[0],
              names.count == 1, let name = names[0], Data(name.utf8).sha256Hex == bindingNameSHA,
              filters == [0: descriptor],
              identity(container, path: "data4.pack/立ち絵/motion/motion_basicset.b", sha: containerSHA, length: 34183),
              identity(bound, path: "data4.pack/立ち絵/もよか_中_巫女2鈴_003通常3.png", sha: boundSHA, length: 283158)
        else { return nil }
        return bound
    }
}
