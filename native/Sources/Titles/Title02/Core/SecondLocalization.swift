import Foundation

/// Verified 1.03 text and image overlays. Locations always refer to the
/// original game records. No patch commands are parsed or executed.
package final class SecondLocalization: Sendable {
    package static let patchName = "美少女万华镜２.exe"
    package static let movieName = "movie/ed_cn.ogv"
    package static let movieSHA = "8190de113de16e7b7b238b2ea204849e84478f3ac0f771a036422062183700bf"
    package static let originalMovie = "e688042bd2bb801d59e8a95030cae5fe0e654bd69c5327036f7488340f5a5ac4"
    static let patchSHA = "63246a0b05b0dea96cd2c785455fa12f1bdad29e93ba5402a17fc00f391f1253"
    static let indexSHA = "6bd8f61a784526be13945b172032ce3581c46f4023f8d9611754a7e4ed156229"

    private struct Index: Decodable {
        let patch, film: String
        let chapters: [String:[[Int]]]
        let images, paths: [String:[Int]]
        let prompts: [String:String]
    }
    private struct Chapter {
        var lines: [Int:String] = [:]
        var choices: [Int:[String]] = [:]
    }
    private let chapters: [String:Chapter]
    private let patch: Data
    private let images, paths: [String:[Int]]
    private let prompts: [String:String]
    private let trackTitles: [String:String]
    private let nowPlaying: [String:String]
    private let localizedContainers: Set<String>
    package let game: SafeDirectory
    package let ending: ScriptLocation

    package init(game: SafeDirectory, profile: SafeDirectory) throws {
        let bytes = try profile.read("display.json",limit:1024*1024)
        guard bytes.sha256Hex == Self.indexSHA else { throw ResourceError.rejected("second_chinese_index") }
        let index = try JSONDecoder().decode(Index.self,from:bytes)
        let payload = try game.read(Self.patchName,limit:64*1024*1024)
        let film = try game.read(Self.movieName,limit:48*1024*1024)
        guard payload.sha256Hex == Self.patchSHA, index.patch == Self.patchSHA,
              film.sha256Hex == Self.movieSHA, index.film == Self.movieSHA, index.chapters.count == 61,
              index.prompts.count == 25 else { throw ResourceError.rejected("second_chinese_identity") }
        self.game = game
        ending = ScriptModuleReference(logicalPath:Self.movieName,sourceFile:Self.movieName,sourceSHA256:Self.movieSHA)
            .wholeFileLocation(byteLength:film.count)
        patch = payload
        images = index.images
        paths = index.paths
        localizedContainers = Set(index.images.keys.compactMap { key in
            key.split(separator:"#",maxSplits:1).first.map(String.init)
        })
        prompts = index.prompts
        struct MusicList: Decodable {
            struct Song: Decodable { let title, zh: String }
            let songs: [Song]
        }
        let gallery = try SafeDirectory(profile.root.deletingLastPathComponent())
            .read("gallery-02/gallery.json",limit:512*1024)
        guard gallery.sha256Hex == "037d822b1804f32487c61ce438a50da51599ecfd199d96d0aaca6de456fb8347" else {
            throw ResourceError.rejected("second_localized_music_catalog")
        }
        let songs = try JSONDecoder().decode(MusicList.self,from:gallery).songs
        var titles: [String:String] = [:]
        for (index,song) in songs.enumerated() {
            let prefix = String(format:"%02d.", index+1)
            titles[prefix+song.title] = prefix+song.zh
        }
        trackTitles = titles
        nowPlaying = Dictionary(songs.map { ($0.title,$0.zh) },uniquingKeysWith:{ first,_ in first })
        var results: [String:Chapter] = [:]
        var counts = [0,0,0]
        for (hash,records) in index.chapters {
            try Task.checkCancellation()
            var chapter = Chapter()
            var previous = 0
            for item in records {
                guard item.count == 4, item[0] > previous, item[1] >= 1_706_588, item[2] > 0,
                      item[2] <= 8192, item[2].isMultiple(of:2), item[1] <= 3_782_870 - item[2],
                      (0...2).contains(item[3]),
                      let raw = String(data:payload[item[1]..<(item[1]+item[2])],encoding:.utf16LittleEndian)
                else { throw ResourceError.rejected("second_chinese_text_range") }
                previous = item[0]
                counts[item[3]] += 1
                let text = raw.replacingOccurrences(of:"\n",with:"").replacingOccurrences(of:"\t",with:"")
                switch item[3] {
                case 0:
                    if text.hasPrefix("[spd,0][pc,"), text.hasSuffix("][spd]") {
                        // The opening intertitles use literal centered text instead of a numeric code unit.
                        chapter.lines[previous] = "[spd,0]" + text.dropFirst(11).dropLast(6) + "[spd]"
                    } else {
                        chapter.lines[previous] = text
                    }
                case 1:
                    guard text.hasPrefix("亂"),text.hasSuffix("亃") else { throw ResourceError.rejected("second_speaker") }
                    chapter.lines[previous] = "【" + text.dropFirst().dropLast() + "】"
                default:
                    let parts = text.components(separatedBy:",")
                    guard parts.count == 3, parts[0] == "^select", !parts[1].isEmpty, !parts[2].isEmpty else {
                        throw ResourceError.rejected("second_chinese_choice")
                    }
                    chapter.choices[previous] = Array(parts.dropFirst())
                }
            }
            results[hash] = chapter
        }
        guard counts == [11687,6007,6] else { throw ResourceError.rejected("second_chinese_coverage") }
        chapters = results
    }

    func track(_ original: String) -> String { trackTitles[original] ?? original }

    func musicCaption(_ text: String) -> String {
        if text == "no select" { return "尚未选曲" }
        guard let separator = text.range(of:"  ",options:.backwards),
              let title = nowPlaying[String(text[..<separator.lowerBound])] else { return text }
        return title + text[separator.lowerBound...]
    }

    func line(_ location: ScriptLocation) -> String? {
        chapters[location.sourceSHA256]?.lines[location.lineNumber]
    }

    func choices(_ location: ScriptLocation) -> [String]? {
        chapters[location.sourceSHA256]?.choices[location.lineNumber]
    }

    private func path(_ file: String) -> String {
        String(file.split(separator:"/",maxSplits:1).last ?? "").lowercased()
    }

    func prompt(_ text: String, frames: [ScriptFrame]) -> String {
        for frame in frames.reversed() {
            let position = (frame.returnIndex ?? 0) - 1
            if let records = frame.returnProgram?.document.records, records.indices.contains(position),
               let value = prompts[path(records[position].location.sourceFile)+"|"+text] { return value }
        }
        return text
    }

    // A static button recipe can select a member before the regular
    // compositor sees it. Apply the same range- and path-bound translation.
    package func staticMember(file: String, container: Data, member: Data) throws -> Data? {
        guard localizedContainers.contains(path(file)), member.starts(with:[0x89,0x50,0x4e,0x47]),
              container.starts(with:Data("abmp12".utf8)),
              let range=container.range(of:member),range.lowerBound>0 else { return nil }
        return try picture(file:file,offset:range.lowerBound,hash:member.sha256Hex)
    }

    package func picture(file: String, offset: Int, hash: String) throws -> Data? {
        guard file.hasPrefix("data"), file.contains(".pack/") else { return nil }
        let logical = path(file)
        guard let ref = (offset == 0 ? paths[logical] : nil) ?? images[logical+"#"+String(offset)+"#"+hash]
        else { return nil }
        guard ref.count == 2, ref[0] > 0, ref[1] > 0, ref[1] < 16*1024*1024,
              ref[0] <= patch.count - ref[1] else { throw ResourceError.rejected("second_chinese_texture") }
        return patch.subdata(in:ref[0]..<(ref[0]+ref[1]))
    }
}
