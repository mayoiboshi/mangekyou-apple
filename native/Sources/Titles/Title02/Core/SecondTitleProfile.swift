import Foundation

/// Identity of the second-title installation. The Mac host owns a distinct
/// save namespace. Windows slots, system files and header templates are not
/// accepted as Orchard saves for this title.
package enum SecondTitleProfile {
    package static let profile = "mangekyou.title02.orchard.v1"
    package static let executable = "美少女万華鏡２.exe"
    package static let settingsFolder = "SecondTitleConfiguration"
    package static let cautionScript = "259076c3394f44e29f88d23a98e2f1efb512a45b8ac39548e214ffb416fdcf6b"
    package static let executableSHA256 = "f4b36fbbdb42bae105517354d3ce02412c8a5ab7e55703dd37f15805afcd2d08"
    package static let configSHA256 = "5f1ba4cb1642dd21fb25b67bb42518318a0110d40b17284a100d035e124bc3f3"
    package static let configScriptSHA = "e2692ec865584f240178def71c1aaa4361c932bc4a474b13d901e3f4f8c50fc5"
    package static let dialogSurfaceSHA = "e9e051914a635c38f06a211b0c1bc9789a0e373ce6ac3218657c6bb2b5863014"
    package static let albumSHA = "55a8a734d2887a2eae5332abd365c4f4cd214abe0123e5ce53b0062f72bec141"
    package static let viewerSHA = "2d76d4ea741b0a846375ae8176e03b9f54361a1e45ab11bd493e6e3534359cc1"
    package static let memorySHA = "f89e3a4f96848f84e5655235eb443c6ee11ca5e4df5d3dc4a96a2127e2c23428"
    package static let trackSHA = "87ae235a32570fa08551f789452c350b7b392767006f05f6dfe4b0544a469c13"
    package static let musicSHA = "ec584ad66fd14e711291073f304afd79bc421b1970835703c4e584fc35f95342"
    static let configLayoutSHA = "68b13a460cc0e55d689959291e62387361443d4972e44e057ca71ab3e0047d59"
    private static let configKnobSHA = "1bf2d1cd0df639fdcc2a18ff0e8c5ff1e5884b14d9f1cc37bd39c5b9280a49e5"
    private static let configTracks: [String:Int32] = [
        "f1f63822d96d87e4210836f2f1441faa2fdd4bdcb6f38f183211272df5b9199a":480,
        "729b08c3d4230cb64b55890a45a53a7e628d2c82cde43b9bbdd5ae9273d8985b":256,
    ]
    package static let startupSHA256 = "7b718e29b2000a658fb66c93b7d48ad366e3625ba01a0ad9c6f34af54b94137e"
    package static let titleSHA256 = "511e6fe6e737d44daba9ff61bd685cda2fa70f99aeeccfaf3ee3688c7abe450a"
    static let quitSHA256 = "c8f348d88aff21620ab13e3bb82cb279dcbf6dd9c5d42467184aeceb3b230895"
    static let resetSHA256 = "45df25b462137c29e276d9fcf2851eaeafd2fe6747914f7c7fbe1b8f0ad03771"

    package static func isTitleEntrance(_ location: ScriptLocation) -> Bool {
        location.sourceSHA256 == titleSHA256 && location.lineNumber == 24
    }

    package static func isTitleExit(_ location: ScriptLocation) -> Bool {
        location.sourceSHA256 == titleSHA256 && location.lineNumber == 64
    }

    /// Only apply the shared fallback when the script belongs to another title.
    package static func startupWaitCanBeSkipped(_ location: ScriptLocation) -> Bool? {
        switch location.sourceSHA256 {
        case titleSHA256: return isTitleEntrance(location)
        case cautionScript: return location.lineNumber == 29
        default: return nil
        }
    }

    package static func isMakerLogoWait(_ location: ScriptLocation?) -> Bool {
        location?.sourceSHA256 == "a41ba7dc86dfbefbbe0d34e1e175cf75876ff07580d5069dfbadb9a3482bd7a3" &&
            location?.lineNumber == 30
    }

    static func isSettingsTrack(knob: ScriptLocation?, track: ScriptLocation?, size: SIMD2<Int32>?) -> Bool {
        guard knob?.sourceSHA256 == configKnobSHA, let track, let width = configTracks[track.sourceSHA256]
        else { return false }
        return size == SIMD2(width, 32)
    }

    static func isSettingsBar(_ location: ScriptLocation) -> Bool {
        location.sourceSHA256 == configLayoutSHA &&
            [46, 56, 66, 76, 86, 96, 106, 116, 126].contains(location.lineNumber)
    }

    static func isReset(_ location: ScriptLocation) -> Bool {
        asciiLower(location.sourceFile) == "data7.pack/script/sequence/onreset.s" &&
            location.lineNumber == 19 && location.sourceSHA256 == resetSHA256
    }

    static func isInitialFileRegistration(_ location: ScriptLocation) -> Bool {
        location.sourceFile == "data7.pack/avg/avgsystem.s" && location.lineNumber == 77 &&
            location.sourceSHA256 == "de91054ea831fda5ec9607c1e4af1d367478c23c24bd80b38781aaae709c2499"
    }

    static func movieHasDefaultMode(_ location: ScriptLocation) -> Bool {
        location.lineNumber == 94 && location.sourceFile == "data7.pack/avg/avgsystem_movieobject.s" &&
            location.sourceSHA256 == "75c23d29388cba4be2e4e8386d41a2901c0c3ba9584924731975a34d9b3c28ec"
    }

    package static func isAlbumViewer(_ location: ScriptLocation?) -> Bool {
        location?.sourceSHA256 == viewerSHA && location?.lineNumber == 183
    }

    static func isAlbumInput(_ location: ScriptLocation) -> Bool {
        location.sourceSHA256 == viewerSHA && location.lineNumber == 283
    }

    // All 34 moving entries use a single clip with matching movie and canvas
    // dimensions. Never infer the size of a general motion container.
    static func supportsAlbumSize(_ site: ScriptLocation, source: ScriptLocation?,
                                  memberCount: Int, width: Int, height: Int) -> Bool {
        guard site.sourceSHA256 == viewerSHA, site.lineNumber == 243,
              memberCount == 1, width == 1280, height == 720, let source else { return false }
        return source.sourceSHA256 == source.rangeSHA256 &&
            source.sourceFile.hasPrefix("data3.pack/image/ev/") && source.sourceFile.hasSuffix(".b")
    }

    static func leavesRouteCase(_ jump: ScriptLocation, from block: ScriptLocation, to label: ScriptLocation) -> Bool {
        guard jump.sourceFile == "data7.pack/avg/include_route.s",
            jump.sourceSHA256 == "a891500669b0c2ffefd010d4a8f468a875ac2ed736db1809d4c0b2e02332a66e",
            block.sourceFile == jump.sourceFile, block.sourceSHA256 == jump.sourceSHA256
        else { return false }
        switch (block.lineNumber, jump.lineNumber) {
        case (170, 172), (188, 190):
            return label.sourceFile == "data8.pack/scenario/root.s"
                && label.sourceSHA256 == "5b3a56632c77a90ae561fc9c8c23d81d802d55b32722bcecebd5e1450a1b5a02"
        case (170, 174):
            return label.sourceFile.hasPrefix("data6.pack/scenario/本編/")
                || label.sourceFile.hasPrefix("data8.pack/scenario/本編/")
        default:
            return false
        }
    }

    // Version 10 is the supported native writer layout. Both markers are
    // local format identifiers, independent of any Windows save headers.
    static let slotMarker = marker("Orchard.Mangekyou.02.slot.v1")
    package static let systemMarker = marker("Orchard.Mangekyou.02.system.v1") + Data("OR02".utf8)

    private static func marker(_ name: String) -> Data {
        let prefix = Data(name.utf8)
        return prefix + Data(repeating: 0, count: 40 - prefix.count)
    }
}
