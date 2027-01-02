import CoreFoundation
import Foundation

/// Read only presentation data from the supported overlay. The original
/// program, history addresses, UI motions and sound bindings stay in use.
struct FirstDirectPatch {
    var display = FirstChinesePatch.Display()
    var textures: [FirstChinesePatch.Raster: Data] = [:]
    private static let invalid = ResourceError.rejected("first_direct_patch_layout")
    private static let japanese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(0x0420))
    private static let chinese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    private static let png = Data([137,80,78,71,13,10,26,10])

    static func build(assets: SafeDirectory, runtime: QlieRuntimeCatalog) throws -> Self {
        guard let packs = assets.qliePacks else { throw invalid }
        let entries = packs.allEntries().filter { $0.packIndex == 8 }
        guard entries.count == 145 else { throw invalid }
        var result = Self()
        var identities = [String]()
        var budget = 40 * 1024 * 1024
        for entry in entries {
            try Task.checkCancellation()
            let path = asciiLower(entry.logicalPath.replacingOccurrences(of: "\\", with: "/"))
            if path == "system/etc/game.dat" || path == "system/etc/message.dat" { continue }
            let key = try ScriptModuleCatalog.key(path)
            let source: String
            if let asset = runtime.resourceIndex[key] {
                source = asset.sourceFile
            } else {
                source = try runtime.catalog.resolve(path).sourceFile
            }
            guard !source.hasPrefix("data8.pack/") else { throw invalid }
            let original = try assets.read(source, limit: min(budget, 12 * 1024 * 1024))
            budget -= original.count
            let overlay = try assets.read(entry.sourceFile, limit: min(budget, 12 * 1024 * 1024))
            budget -= overlay.count
            let digest = original.sha256Hex
            identities.append("\(source)\t\(digest)\t\(overlay.sha256Hex)\n")
            if path.hasPrefix("scenario/") {
                try result.story(path, digest, original, overlay)
            } else if path.hasSuffix(".png") || path.hasSuffix(".b") {
                try result.images(source, digest, original, overlay)
            } else if path == "script/soundmode/list.txt" {
                try result.music(original, overlay)
            } else if path.hasSuffix(".s") {
                try result.interface(path, digest, original, overlay)
            } else if path != "script/config/default.txt" {
                throw invalid
            }
        }
        // Bind the complete set of displayed members to the reviewed JP/zh pair.
        // The key includes the original physical path as well as both file hashes.
        let ordered = identities.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.joined()
        guard Data(ordered.utf8).sha256Hex == "92d82fe2c5156f8eed8a343a04f9df3e9bc6dbd31bb796b3849fad61576e7ce4" else {
            throw ResourceError.rejected("first_direct_patch_sources")
        }
        let d = result.display
        guard d.scenes.count == 9, d.scenes.values.reduce(0, { $0 + $1.lines.count }) == 7917,
              d.scenes.values.reduce(0, { $0 + $1.tags.count }) == 50,
              d.dialogs.values.reduce(0, { $0 + $1.count }) == 23,
              d.direct.values.reduce(0, { $0 + $1.count }) == 7,
              d.names.count == 15, d.captions.count == 15, d.tracks.count == 16,
              result.textures.count == 115 else { throw invalid }
        return result
    }

    // Split before decoding. Some UI scripts mix Japanese identifiers and
    // Chinese display strings on adjacent lines.
    private static func lines(_ data: Data, trim: Bool = false) -> [Data] {
        data.split(separator: 10, omittingEmptySubsequences: false).map { raw in
            var line = raw.last == 13 ? raw.dropLast() : raw
            guard trim else { return line }
            while let first = line.first, first == 9 || first == 32 { line = line.dropFirst() }
            while let last = line.last, last == 9 || last == 32 { line = line.dropLast() }
            return line
        }
    }

    private static func decode(_ data: Data, _ encoding: String.Encoding) throws -> String {
        guard let value = String(data: data, encoding: encoding), !value.utf8.contains(0),
              value.utf8.count <= 8192 else { throw invalid }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private mutating func story(_ path: String, _ digest: String, _ original: Data, _ overlay: Data) throws {
        // Compare raw records before trimming. A line differing only in
        // padding can still have different CP932 and GBK interpretations.
        let jp = Self.lines(original), zh = Self.lines(overlay)
        guard jp.count == zh.count else { throw Self.invalid }
        var lines = [Int: String](), tags = [Int: [String]]()
        for i in jp.indices where jp[i] != zh[i] {
            let before = try Self.decode(jp[i], Self.japanese)
            let after = try Self.decode(zh[i], Self.chinese)
            if before.hasPrefix("^") {
                let left = before.components(separatedBy: ","), right = after.components(separatedBy: ",")
                guard left.count == right.count, left[0] == right[0] else { throw Self.invalid }
                if left[0] == "^mload" { continue }
                guard ["^select","^saveroute","^savescene","^savedate"].contains(left[0]),
                      right.dropFirst().allSatisfy({ $0.utf8.count < 1024 }),
                      left[0] != "^select" || (right.count == 3 && !right[1].isEmpty && !right[2].isEmpty)
                else { throw Self.invalid }
                tags[i + 1] = Array(right.dropFirst())
            } else {
                guard let first = before.unicodeScalars.first, !first.isASCII, first != "％" else { throw Self.invalid }
                if after.isEmpty {
                    guard path.hasSuffix("/kk_main_03.s"), i + 1 == 3444 else { throw Self.invalid }
                    continue
                }
                guard !after.replacingOccurrences(of: "[f,0]", with: "")
                    .replacingOccurrences(of: "[f,5]", with: "").contains("[") else { throw Self.invalid }
                lines[i + 1] = after
            }
        }
        if !lines.isEmpty || !tags.isEmpty {
            display.scenes[digest] = .init(lines: lines, tags: tags)
        }
    }

    private static func quoted(_ line: Data, after prefix: String, whole: Bool = true) -> Data? {
        guard line.starts(with: prefix.utf8), let start = line.firstIndex(of: 34) else { return nil }
        let content = line[(start + 1)...]
        guard let end = content.firstIndex(of: 34), end > start + 1,
              !whole || end == line.endIndex - 1 else { return nil }
        return line[(start + 1)..<end]
    }

    private mutating func interface(_ path: String, _ digest: String, _ original: Data, _ overlay: Data) throws {
        let jp = Self.lines(original, trim: true), zh = Self.lines(overlay, trim: true)
        let direct = path == "script/config/layout.s" || path == "script/config/page_config.s" ||
            path.hasPrefix("script/saveload/main_")
        for i in zh.indices {
            let line = zh[i]
            if path == "script/log/main.s", (218..<250).contains(i),
               let value = Self.quoted(line, after: "\\cal,actname=\""),
               let key = Self.quoted(zh[i - 1], after: "\\ans,\"") {
                display.names[try Self.decode(key, Self.japanese)] = try Self.decode(value, Self.chinese)
            }
            guard i < jp.count, line != jp[i] else { continue }
            for command in ["ShowAnswer", "ShowMessage", "KeepMessageEnable"] {
                let prefix = "\\sub,@@!Dialog\(command),"
                guard let key = Self.quoted(jp[i], after: prefix, whole: false),
                      let value = Self.quoted(line, after: prefix, whole: false) else { continue }
                let text = try Self.decode(value, Self.chinese)
                guard !text.contains("]"), text.utf8.count < 512 else { throw Self.invalid }
                display.dialogs[digest, default: [:]][i + 1] = [try Self.decode(key, Self.japanese), text]
            }
            guard let output = Self.quoted(line, after: "\\o,\"") else { continue }
            if direct, jp[i].starts(with: "\\o,\"".utf8) {
                display.direct[digest, default: [:]][i + 1] = try Self.decode(output, Self.chinese)
            }
            if path == "library/avg/avgsystem_custom.s", (508...545).contains(i),
               output.starts(with: "[c,$".utf8), let close = output.firstIndex(of: 93),
               let key = Self.quoted(zh[i - 1], after: "\\ans,\"") {
                display.captions[try Self.decode(key, Self.japanese)] =
                    try Self.decode(output[(close + 1)...], Self.chinese)
            }
        }
    }

    private mutating func music(_ original: Data, _ overlay: Data) throws {
        let jp = Self.lines(original), zh = Self.lines(overlay)
        guard jp.count == zh.count else { throw Self.invalid }
        for i in jp.indices where !jp[i].isEmpty {
            let a = try Self.decode(jp[i], Self.japanese), b = try Self.decode(zh[i], Self.chinese)
            guard let l = a.lastIndex(of: ","), let r = b.lastIndex(of: ","), a[l...] == b[r...],
                  !b[..<r].isEmpty, !b[..<r].contains("[") else { throw Self.invalid }
            let number = String(format: "%02d.", i + 1)
            display.tracks[number + a[..<l]] = number + b[..<r]
        }
    }

    private static func streams(_ data: Data) throws -> [(offset: Int, bytes: Data)] {
        var results = [(Int, Data)](), cursor = 0
        while let marker = data.range(of: png, in: cursor..<data.count) {
            guard results.count < 256 else { throw invalid }
            cursor = marker.upperBound
            for _ in 0..<4096 {
                guard cursor <= data.count - 12 else { throw invalid }
                let length = data[cursor..<(cursor + 4)].reduce(0) { $0 * 256 + Int($1) }
                let end = data[(cursor + 4)..<(cursor + 8)].elementsEqual("IEND".utf8)
                guard length <= data.count - cursor - 12 else { throw invalid }
                cursor += 12 + length
                if end {
                    guard length == 0, cursor - marker.lowerBound >= 24 else { throw invalid }
                    results.append((marker.lowerBound, data.subdata(in: marker.lowerBound..<cursor)))
                    break
                }
            }
            guard results.last?.0 == marker.lowerBound else { throw invalid }
        }
        return results
    }

    private mutating func images(_ source: String, _ digest: String, _ original: Data, _ overlay: Data) throws {
        if source.hasSuffix(".png") {
            // A loose resource may be tiled DPNG in the original and a
            // single PNG in the patch. Its binding covers the whole file.
            guard overlay.starts(with: Self.png) else { throw Self.invalid }
            if original != overlay {
                textures[.init(file: source, source: digest, originalDigest: digest, originalOffset: 0)] = overlay
            }
            return
        }
        let jp = try Self.streams(original), zh = try Self.streams(overlay)
        guard !jp.isEmpty, jp.count == zh.count else { throw Self.invalid }
        for (base, replacement) in zip(jp, zh) where base.bytes != replacement.bytes {
            guard base.bytes[16..<24] == replacement.bytes[16..<24] else { throw Self.invalid }
            let key = FirstChinesePatch.Raster(file: source, source: digest,
                originalDigest: base.bytes.sha256Hex, originalOffset: base.offset)
            textures[key] = replacement.bytes
        }
    }
}
