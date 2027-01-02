import Foundation

/// Identities and script sites for the first title. The localized profile
/// shares the original startup, script locations and save format.
package enum FirstTitleProfile {
    package static let japanese = "title01-jp-v1"
    static let faceWindow = "72c6d2b0195814681794e726b6015faf954a25705a5e169d9546877d6c487c0d"
    package static let faceByteLimit = 256 * 1024

    package static func faceName(_ path: String) -> String? {
        guard path.hasPrefix("data1.pack/charaface/"), path.hasSuffix(".png"),
              (try? SafeDirectory.components(path).count) == 4 else { return nil }
        return String(path.dropFirst("data1.pack/".count))
    }
    package static let executable = "美少女万華鏡－１－.exe"
    package static let settingsFolder = "FirstTitleConfiguration"

    /// The same padded images occur in several titles. The first game's
    /// type-6 keys set the active extent for both the host and script clicks.
    package static func musicRailSize(callback: String, digest: String,
                                      bitmap: SIMD2<Int32>) -> SIMD2<Int32>? {
        guard SoundmodeBarPointerCandidate.supports(callback:callback,trackSHA256:digest,trackSize:bitmap)
        else { return nil }
        return asciiLower(callback) == "@@!seek" ? SIMD2(399,20) : SIMD2(196,16)
    }

    static func musicPointerValue(callback: String, digest: String, bitmap: SIMD2<Int32>,
                                  origin: SIMD2<Int32>, maximum: Int32, pointer: SIMD2<Int32>) -> Int32? {
        guard let rail = musicRailSize(callback:callback,digest:digest,bitmap:bitmap), maximum > 0,
              (0..<Int64(rail.x)).contains(Int64(pointer.x) - Int64(origin.x)),
              (0..<Int64(rail.y)).contains(Int64(pointer.y) - Int64(origin.y)),
              let geometry = BarPointerGeometry(knobLength:0,trackLength:rail.x,maximum:maximum)
        else { return nil }
        return geometry.value(pointer:pointer.x,origin:origin.x,rounding:.nearestEven)
    }

    static let startup = "754a343bd5dd17442d38ad8d5ad358af026eceb87d0d8205e825834edfa55c7c"
    static let titleScript = "77f0e1395a0a322ba9b79b6e3cc81af2de869d5545b33fe4f0d0155e7d0328d3"
    private static let makerScript = "6bd46e301a95f2498a8b55e36379235397d5f135a7292c936ad96eca3281806d"

    // The layout starts a movie object, then keeps it alive for \clk,5000+250.
    // Only that wait overlaps playback. The notice has its own identical timer.
    package static let logoTicks: Int32 = 5_250
    package enum StartupWait: String, Sendable { case notice, logo, title }

    /// The status points to the record *after* the active click wait.
    package static func startupWait(at location: ScriptLocation?) -> StartupWait? {
        guard let location else { return nil }
        switch (location.sourceFile, location.sourceSHA256, location.lineNumber) {
        case ("data7.pack/script/makerlogo/main.s", makerScript, 27): return .notice
        case ("data7.pack/script/makerlogo/main.s", makerScript, 32): return .logo
        case ("data7.pack/script/title/main.s", titleScript, 25): return .title
        default: return nil
        }
    }

    // AVG_FadeObject waits with \clk,t at line 282. As with startup waits
    // the VM reports the following record, not the wait itself.
    static let fadeScript = "af0158fc7ae89f1d73e43f2e2fec2682edfe78578d496dbb5b9ae5ac2015a1c8"

    package static func isDialogueFadeWait(_ location: ScriptLocation?) -> Bool {
        guard let location, location.lineNumber == 283 else { return false }
        return location.sourceFile == "data7.pack/library/avg/avgsystem_fadeobject.s" &&
            location.sourceSHA256 == fadeScript
    }

    static let selection = "9170e435c104355dc9f5f4f56ea106231bef2c33b07d3a024a7b2cba2cbdce0d"
    private static let configLayout = "16e6ae4fc2330121cd86f3e15ca222fc4a9224747221b7e5ee9d81e5e9e4f487"
    static let configKnob = "b0b2fa43b568b49fbcabfe8e0d9ce24ab07ad8e326ef8e5e3c75f9e9f1e89248"
    static let configTracks: [String: Int32] = [
        "d9686693ae89737a1f9a4f8a0d0dd62fccbfc422a19d4cd42263f8380daefd92": 480,
        "a6e2cf49ea273bdce90689b34f68f2c1bdf2e6b784c3f43f3d36e6644de12a4f": 256
    ]

    package static func validate(configuration: Data, modules: [ScriptModuleReference], externalProvider: URL?) throws {
        guard configuration.sha256Hex == "7b4c68ccc67cbb52f93f45c0bffa7b6f10d3642a9e5977ce785c14b97c3919ad",
              modules.contains(where: { $0.sourceFile == "data0.pack/startup.s" && $0.sourceSHA256 == startup }),
              externalProvider == nil else {
            throw ResourceError.rejected("first_title_profile_mismatch")
        }
    }

    // Title 01 pads the face window switch with tabs. Its handler only
    // consumes ParamInt[0]. Preserve ParamStr and all source byte ranges.
    static func faceWindowFlag(_ record: ScriptRecord, handler: String) -> Int32? {
        guard record.kind == .lineTag, record.fields.count == 1,
              asciiLower(record.command ?? "") == "facewindow",
              asciiLower(handler) == "@@!avg_facewindowenable" else { return nil }
        let bytes = record.fields[0].raw.utf8
        guard let digit = bytes.first, digit == 48 || digit == 49,
              bytes.dropFirst().allSatisfy({ $0 == 9 || $0 == 32 }) else { return nil }
        return Int32(digit - 48)
    }

    static func isSettingsBar(_ location: ScriptLocation) -> Bool {
        location.sourceSHA256 == configLayout &&
            [100, 116, 152, 220, 230, 253, 276, 299, 322].contains(location.lineNumber)
    }

    static func isFontPreview(_ text: String, at location: ScriptLocation) -> Bool {
        switch (location.sourceSHA256, location.lineNumber) {
        case (configLayout, 203): return text.hasPrefix("[f,0][s,20,20][p,10,-10][c,$FFFFFFFF][n,10]")
        case (ScriptMachine.firstConfigurationPage, 303): return text.hasPrefix("[f,0][s,28,28][p,16,3]")
        default: return false
        }
    }

    static func isDialogueLibrary(_ location: ScriptLocation) -> Bool {
        location.sourceFile == "data7.pack/library/avg/avgsystem.s" &&
            location.sourceSHA256 == "62dfdf4404edc7e250163e43fb8d0e51ab8cbf5c7ae1da756e9f5bd041e61249"
    }

    static func isReset(_ location: ScriptLocation) -> Bool {
        asciiLower(location.sourceFile) == "data7.pack/script/sequence/onreset.s" &&
            location.lineNumber == 14 && location.sourceSHA256 == "66db5783c17bb4cd140e51a9249f50e6842963c37f5f473372ff9caf74732337"
    }
}
