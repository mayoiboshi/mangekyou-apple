import Foundation

/// The audited K18 images are three standalone JPEGs and a tiled
/// continuation. The descriptor is one ordered pipeline in slot zero.
package enum K18SepiaFilterProfile {
    package static let descriptor = "chroma,-100\\colorfill,$FF442211,2"
    private static let resources: [String: (path: String, length: Int, height: Int)] = [
        "7c8e98119619521f29a3e689840ddf2e184a30cd20d8f955334e695c0993cd84":
            ("data3.pack/画像/biman01/n01_1_16.jpg", 513698, 720),
        "462d99d8a9e4462e89537c49954d6670a01641df522a4465ad21dbe20cbb5e1f":
            ("data3.pack/画像/biman02/ev/c_息を吹き込むする雫.jpg", 447600, 720),
        "44c4410080900899c610a656181dc35c38737d6e3f736e105f6bf73b5d8a54c5":
            ("data3.pack/画像/biman03/c_添い寝ハーレム_1.jpg", 315995, 383)
    ]

    // The next K18 scene uses this exact tiled DPNG. It is admitted
    // separately to preserve the continuation's transparent boundaries.
    package static func isContinuationDPNG(_ source: ScriptLocation) -> Bool {
        source.sourceFile == "data3.pack/画像/biman04/cutin/hc_6_1.png" &&
            source.sourceSHA256 == "c7cb9fdf67aac2e7a70fb80ce7e11bb19b30d2b57d88eca554c9bbec4177610b" &&
            source.rangeSHA256 == source.sourceSHA256 && source.byteOffset == 0 && source.byteLength == 701783
    }

    package static func height(for source: ScriptLocation) -> Int? {
        if isContinuationDPNG(source) { return 720 }
        guard let pin = resources[source.sourceSHA256], source.sourceFile == pin.path,
              source.byteOffset == 0, source.byteLength == pin.length,
              source.rangeSHA256 == source.sourceSHA256 else { return nil }
        return pin.height
    }

    // An older, disabled background in the K18 save retains the legacy
    // animation-speed mirror. Its independent action clock is not active.
    package static func matchesInactiveClockBackground(_ source: ScriptLocation) -> Bool {
        source.sourceFile == "data3.pack/画像/bg/bg_彼岸花畑現実.jpg" &&
            source.sourceSHA256 == "96b08ded559d66229066067466a4db4fdb5e6843ca72df8d0369b207abd9cd73" &&
            source.rangeSHA256 == source.sourceSHA256 && source.byteOffset == 0 && source.byteLength == 555674
    }

    package static func matchesActiveWhiteClockSource(_ source: ScriptLocation) -> Bool {
        source.sourceFile == "data3.pack/画像/bg/color_白.jpg" &&
            source.sourceSHA256 == "f3ee6dc7062f54840b7bcfe0cf1800a0bb5e7086a35abf67ad5818b279a8b7e5" &&
            source.rangeSHA256 == source.sourceSHA256 && source.byteOffset == 0 && source.byteLength == 15027
    }

    package static func matches(source: ScriptLocation?, member: Int32?,
                                bindings: [Int32: ScriptLocation], filters: [Int32: String]) -> Bool {
        guard let source, height(for: source) != nil, member == 0, bindings.isEmpty else { return false }
        return filters == [0: descriptor]
    }
}
