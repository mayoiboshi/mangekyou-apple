import Foundation
import MangekyouCore

/// Paths are written into the local bundle at installation. Neither the
/// game nor its media are embedded in the application.
struct FifthLocalLaunch: Decodable, Sendable {
    let game: String
    let assets: String
    let profile: String
    let decoder: String
    let saves: String
    let simplifiedChineseSaves: String?

    static var isBundled: Bool {
        Bundle.main.object(forInfoDictionaryKey: "MangekyouFifthPlayer") as? Bool == true
    }

    static let selfCheck = isBundled && Array(CommandLine.arguments.dropFirst()) == ["--verify-title05"]

    static func load() throws -> PlayerLaunch {
        guard let resources = Bundle.main.resourceURL, isBundled else {
            throw ResourceError.rejected("fifth_local_player_missing")
        }
        let bytes = try SafeDirectory(resources).read("Playback05.json", limit: 32 * 1024)
        let selected = try JSONDecoder().decode(Self.self, from: bytes)
        var arguments = ["--assets-dir", selected.assets, "--replay-dir", selected.profile,
                         "--game-dir", selected.game, "--ffmpeg", selected.decoder]
        if let route = FifthRoute.selected {
            arguments += try route.arguments(for: selected)
        } else if selfCheck {
            let location = ProcessInfo.processInfo.environment["TMPDIR"] ?? FileManager.default.temporaryDirectory.path
            guard let canonical = location.withCString({ realpath($0, nil) }) else {
                throw ResourceError.system("player_verification_temporary_root", errno)
            }
            let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            free(canonical)
            var protectedPaths = [selected.game, selected.assets, selected.profile, selected.saves]
            if let chinese = selected.simplifiedChineseSaves { protectedPaths.append(chinese) }
            for readOnly in protectedPaths {
                let protected = URL(fileURLWithPath: readOnly).resolvingSymlinksInPath().standardizedFileURL
                guard !root.pathComponents.starts(with: protected.pathComponents) else {
                    throw ResourceError.rejected("fifth_player_verification_root")
                }
            }
            let scratch = try SafeDirectory(root).ensureSubdirectory("title05-check-\(UUID().uuidString)")
            arguments += ["--save-dir", scratch.root.path, "--check-title-quit=yes"]
        } else {
            arguments += ["--save-dir", selected.saves]
        }
        guard var launch = PlayerLaunch(arguments: arguments) else {
            throw ResourceError.rejected("fifth_local_paths_unavailable")
        }
        if let chinese = selected.simplifiedChineseSaves {
            guard FifthRoute.selected == nil, let local = launch.saveURL else {
                throw ResourceError.rejected("fifth_chinese_story_profile")
            }
            if selfCheck {
                // Self-check only uses its temporary bank.
                launch.simplifiedChineseSaves = local
            } else {
                let sibling = local.deletingLastPathComponent().appendingPathComponent("SimplifiedChinese", isDirectory: true)
                guard local.lastPathComponent == "SaveData", sibling.path == chinese else {
                    throw ResourceError.rejected("fifth_chinese_bank_invalid")
                }
                launch.simplifiedChineseSaves = try SafeDirectory(sibling).root
            }
        }
        return launch
    }
}

enum FifthMediaTools {
    private struct Manifest: Decodable {
        let libraries: [String: String]
        let symlinks: [String: String]
    }

    private static func mediaRoot(_ decoder: URL) -> URL {
        decoder.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    private static func libraryFolders(_ decoder: URL) -> [URL] {
        let media = mediaRoot(decoder)
        return ["ffmpeg/9.1/lib", "x265/4.3/lib"].map { media.appendingPathComponent($0, isDirectory: true) }
    }

    static func verify(_ decoder: URL) throws {
        let lock = mediaRoot(decoder).deletingLastPathComponent()
        let directory = try SafeDirectory(lock)
        let bytes = try directory.read("pinned.json", limit: 256 * 1024)
        guard bytes.sha256Hex == "4d8971b8e71d90496dec0d0e35d24a1e8566891917083655ab6c938ad6e352d1",
              decoder.path == lock.appendingPathComponent("media/ffmpeg/9.1/bin/ffmpeg").path,
              try directory.read("media/ffmpeg/9.1/bin/ffmpeg", limit: 32 * 1024 * 1024).sha256Hex == FifthTitle.decoderSHA,
              try directory.read("media/ffmpeg/9.1/bin/ffprobe", limit: 32 * 1024 * 1024).sha256Hex ==
                "d8d1289a6ab0edacc8c7f4667da2f4f6633eddc2ca1b277f8ead3f57ae8f73f5" else {
            throw ResourceError.rejected("fifth_media_tool_identity")
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: bytes)
        let fm = FileManager.default
        var entries: Set<String> = []
        for (path, digest) in manifest.libraries {
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : lock.appendingPathComponent(path)
            let parent = try SafeDirectory(url.deletingLastPathComponent())
            guard try parent.read(url.lastPathComponent, limit: 32 * 1024 * 1024).sha256Hex == digest else {
                throw ResourceError.rejected("fifth_decoder_dependency_changed")
            }
            entries.insert(url.path)
        }
        for (alias, destination) in manifest.symlinks {
            let url = lock.appendingPathComponent(alias)
            guard !destination.contains("/"),
                  try fm.destinationOfSymbolicLink(atPath: url.path) == destination,
                  entries.contains(url.deletingLastPathComponent().appendingPathComponent(destination).path) else {
                throw ResourceError.rejected("fifth_decoder_alias_changed")
            }
            entries.insert(url.path)
        }
        for folder in libraryFolders(decoder) {
            _ = try SafeDirectory(folder)
            let expected = Set(entries.filter { $0.hasPrefix(folder.path + "/") })
            let actual = try fm.contentsOfDirectory(atPath: folder.path).map { folder.appendingPathComponent($0).path }
            guard Set(actual) == expected else { throw ResourceError.rejected("fifth_decoder_folder_changed") }
        }
    }

    static func configure(_ process: Process, decoder: URL) {
        guard FifthLocalLaunch.isBundled || FirstLocalLaunch.isBundled else { return }
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DYLD_") }
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        env["DYLD_LIBRARY_PATH"] = libraryFolders(decoder).map(\.path).joined(separator: ":")
        process.environment = env
    }
}
