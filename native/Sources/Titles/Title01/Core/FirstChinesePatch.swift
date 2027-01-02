import Foundation

/// A display overlay for the known first-title translation. Script addresses,
/// callback targets and asset identities remain those of the original game.
package final class FirstChinesePatch: Sendable, Equatable {
    package static let profile = "title01-zh-Hans-v1"
    package static let mapDigest = "0fe235235d32dae9516457be5f2dd33d5c28f119b5a62ded7011bcea05fbdefb"
    private static let patchDigest = "b9de45f448c2cbb79e4e653a19a8ef7baf681db2369bf48282d8e6f30b5de65e"

    struct Scene: Decodable, Sendable, Equatable {
        let lines: [Int: String]
        let tags: [Int: [String]]
    }
    private struct Texture: Decodable, Sendable {
        let file, source, originalDigest, digest: String
        let originalOffset, offset, length: Int
    }
    private struct Map: Decodable, Sendable {
        let profile, patch, catalog: String
        let rasters: [Texture]
    }
    struct Display: Decodable, Equatable, Sendable {
        var scenes: [String: Scene] = [:]
        var dialogs: [String: [Int: [String]]] = [:]
        var direct: [String: [Int: String]] = [:]
        var names: [String: String] = [:]
        var captions: [String: String] = [:]
        var tracks: [String: String] = [:]
    }
    struct Raster: Hashable, Sendable {
        let file, source, originalDigest: String
        let originalOffset: Int
    }
    private let map: Display
    private let textures: [Raster: Data]

    package static func == (lhs: FirstChinesePatch, rhs: FirstChinesePatch) -> Bool {
        lhs.map == rhs.map && lhs.textures == rhs.textures
    }

    package static func isSupported(_ archive: Data) -> Bool {
        archive.count == 15_604_052 && archive.sha256Hex == patchDigest
    }

    package static func isInstalled(in game: SafeDirectory) throws -> Bool {
        let path = "GameData/data8.pack"
        do {
            return try game.withFile(path) { fd, size in
                guard size == 15_604_052 else { return false }
                return try isSupported(SafeDirectory.read(fd: fd, offset: 0, count: Int(size)))
            }
        } catch ResourceError.system("open_component", ENOENT) {
            return false
        }
    }

    package init(game: SafeDirectory, assets: SafeDirectory, runtime: QlieRuntimeCatalog) throws {
        guard runtime.title == .title01, try Self.isInstalled(in: game) else {
            throw ResourceError.rejected("first_chinese_patch_identity")
        }
        let built = try FirstDirectPatch.build(assets: assets, runtime: runtime)
        map = built.display
        textures = built.textures
    }

    package init(index: Data, archive: Data, catalogSHA256: String) throws {
        guard index.count <= 2 * 1024 * 1024, index.sha256Hex == Self.mapDigest,
              Self.isSupported(archive) else {
            throw ResourceError.rejected("first_chinese_patch_identity")
        }
        let parsed = try JSONDecoder().decode(Map.self, from: index)
        let display = try JSONDecoder().decode(Display.self, from: index)
        guard parsed.profile == Self.profile, parsed.patch == Self.patchDigest,
              parsed.catalog == catalogSHA256, display.scenes.count == 9 else {
            throw ResourceError.rejected("first_chinese_catalog_identity")
        }
        var images: [Raster: Data] = [:]
        var offsets: [String: Set<Int>] = [:]
        for r in parsed.rasters {
            guard r.offset >= 0, r.length > 0, r.offset <= archive.count - r.length,
                  offsets[r.file, default: []].insert(r.originalOffset).inserted else {
                throw ResourceError.rejected("first_chinese_texture_range")
            }
            let data = archive.subdata(in: r.offset..<(r.offset+r.length))
            guard data.sha256Hex == r.digest else { throw ResourceError.rejected("first_chinese_texture_digest") }
            images[Raster(file: r.file, source: r.source, originalDigest: r.originalDigest,
                          originalOffset: r.originalOffset)] = data
        }
        self.map = display
        self.textures = images
    }

    package func raster(_ source: ScriptLocation) -> Data? {
        textures[Raster(file: source.sourceFile, source: source.sourceSHA256,
                        originalDigest: source.rangeSHA256, originalOffset: source.byteOffset)]
    }

    func text(_ at: ScriptLocation) -> String? {
        map.scenes[at.sourceSHA256]?.lines[at.lineNumber]
    }

    func arguments(_ record: ScriptRecord) -> [String]? {
        guard record.kind == .lineTag, let tag = record.command,
              ["select", "saveroute", "savescene", "savedate"].contains(asciiLower(tag)),
              let values = map.scenes[record.location.sourceSHA256]?.tags[record.location.lineNumber],
              values.count == record.fields.count else { return nil }
        return values
    }

    func dialog(_ at: ScriptLocation, original: String) -> String? {
        guard let pair = map.dialogs[at.sourceSHA256]?[at.lineNumber],
              pair.count == 2, pair[0] == original else { return nil }
        return pair[1]
    }

    func output(_ text: String, at: ScriptLocation) -> String {
        if let localized = map.direct[at.sourceSHA256]?[at.lineNumber] { return localized }
        if at.sourceSHA256 == ScriptMachine.firstMusicPage, at.lineNumber == 337 {
            return map.tracks[text] ?? text
        }
        let speaker = at.sourceFile == "data7.pack/library/avg/avgsystem_custom.s"
        if speaker, (512...530).contains(at.lineNumber), text.hasPrefix("[c,"),
           let end = text.firstIndex(of: "]") {
            let name = text[text.index(after: end)...].replacingOccurrences(of: "　", with: "")
            if let localized = map.captions[name] ?? map.names[name] { return String(text[...end]) + localized }
        }
        if (speaker && at.lineNumber == 504) || at.sourceSHA256 == ScriptMachine.firstLogScript,
           let open = text.firstIndex(of: "【"), let close = text[open...].firstIndex(of: "】"),
           let name = map.names[String(text[text.index(after: open)..<close])] {
            return String(text[...open]) + name + String(text[close...])
        }
        return text
    }
}
