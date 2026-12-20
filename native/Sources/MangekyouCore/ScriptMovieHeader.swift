import Foundation

public enum ScriptMovieHeader {
    // Whole-file identities with consecutive video PTS starting at zero.
    // Only the first pass is bounded. Multiplexed audio has a separate clock.
    package static let snowFirstPass: [String: (bytes: Int, frames: Int32, fps: Int32)] = [
        "218ff4e18299311447baebd0d641e099dfd5e8f4df2c980987fe1a21fda697a1": (6_097_447, 202, 30),
        "b9bb9945cae08dcfa513b5c5583c47b2547b059597a273484f8b24e299f94968": (129_784, 19, 30),
        "640b106d18eee6a17e778c92c8f602c392080f9392dd0017a43d3234e40fe788": (72_544_601, 628, 24),
        "a31915fd747bab6e04fdf2e41438061b28b84e209d8bdcee13bedc004232f307": (19_124_532, 200, 30),
        "288c27bf69e11706180ed2f5d988a1abda4f53ac4fcad02dea439876af3c83da": (239_524, 20, 30),
        "4027fd0cb6181a2a658a54468989e367b94baba5da1039a1ff5ade4ff6a686da": (8_146_060, 80, 30),
        "91b766cc258bf5254b60ba011720c05ca8ecd13d10088aa701103819eeab54b7": (460_280, 25, 30),
        "77bc5716485de45da109b43694b162c1a3032b32828a8459c5fc368e820a7f49": (19_150_804, 200, 30),
        "3bcdcf518c2f657cf6daa38d821046cce7b18c56ff21e611e5e4f6761dd2fcbd": (19_093_063, 200, 30),
        "ca19bf05849407563305cb4117b49e57deeb1883c1aa259d4056b8a153cade25": (19_001_020, 200, 30),
        "32edc9a620e920d4eb2c8362e06bae377a44efe01a262b56d35400df01f47f4c": (19_110_190, 200, 30),
        "050807b9ced5d4dc2537a586f9261017e25d3880da9368e9314e517cfdaa667c": (19_063_367, 200, 30),
        "de368e34142886c4211b6a1a1efb77c9b892e635d4eccba0d363785b806cad5a": (19_136_389, 200, 30),
        "24afadcc1ff7c6aea71a3eeedecc67de9606bf9b3eef8bc9182fbbf74e608c6b": (19_044_240, 200, 30),
        "95e03c9c69499123acd7c88f002b2d983ab6be1def870407b56b7d19fe6c7571": (19_054_046, 200, 30),
        "f87c6ee9789c8b036d1e50fce39268d4562923f23e6e5a4512e15058f040747a": (8_138_148, 80, 30),
        "af03185b6248d202f60b573c82d978fae05a6acdba14a387bb4fcc87218e5fbd": (8_102_848, 80, 30),
        "bc993a7529ce0138c145351042760f00fedbe2e85755dfbc0ce080924baf61e2": (160_330, 18, 30),
        "43d4aad2115d4cfba5f6d05ef3373469a6d179157fafa9c9e4a9a4da1a0fb834": (57_544_290, 404, 30),
    ]

    // y11-01.s:5697..5699. These independent image clocks survive the
    // hide/re-enable sequence at :7347..7468 and have 300 PTS at 30 Hz.
    package static let snowLightLayers: [String: (file: String, bytes: Int, priority: Int32)] = [
        "5a5c312eafa164f509ba20b75dd8c39ca7b5079bd99f0de52c014e134e3bf938":
            ("snowfall_light_back(demo2.0).ogv", 5_152_898, 100),
        "f7a188e419fa581b09da3ca6d576ce9f027c7001a610ebc767e1f319cd4ec6ae":
            ("snowfall_light_middle(demo2.0).ogv", 1_396_371, 210),
        "b6b360d9bcfd271536586c4754b98f23c4c6cf947a7a2e481045f32f1973c5ff":
            ("snowfall_light_fore(demo2.0).ogv", 643_817, 430)
    ]

    package static let snowFilmOverlayDigest = "318c29a0b3af1603c180506c5951f6cb193e0ea43e7127599b9dab7eb08bc88c"
    package static let snowSpeedLinesDigest = "110b8033e99729cdd7f3e1070794b44312535043b658225a78a6c574de667323"

    static let standaloneVideoByteLimit = SafeDirectory.maximumMovieResourceBytes

    static func validateVorbis(_ data: Data) throws {
        _ = try packetOffset(data, identification: Data([0x01]) + Data("vorbis".utf8), minimumPacket: 30,
                     failure: "ogg_vorbis_identification_missing")
    }

    static func validateButtonSound(_ data: Data) throws {
        if data.count >= 12, data.prefix(4).elementsEqual("RIFF".utf8),
           data.dropFirst(8).prefix(4).elementsEqual("WAVE".utf8) { return }
        try validateVorbis(data)
    }

    public static func theoraDimensions(_ data: Data) throws -> (Int, Int) {
        let start = try packetOffset(data, identification: Data([0x80]) + Data("theora".utf8),
            minimumPacket: 42, failure: "ogg_theora_identification_missing")
        func dimension(_ offset: Int) -> Int {
            let i = start + offset
            return (Int(data[i]) << 16) | (Int(data[i+1]) << 8) | Int(data[i+2])
        }
        return (dimension(14), dimension(17))
    }

    /// The frame-rate ratio in the bounded Theora identification packet.
    public static func theoraFrameRate(_ data: Data) throws -> (numerator: UInt32, denominator: UInt32) {
        let start = try packetOffset(data, identification: Data([0x80]) + Data("theora".utf8),
            minimumPacket: 42, failure: "ogg_theora_identification_missing")
        func word(_ offset: Int) -> UInt32 {
            (0..<4).reduce(UInt32(0)) { ($0 << 8) | UInt32(data[start + offset + $1]) }
        }
        let numerator = word(22), denominator = word(26)
        guard numerator > 0, denominator > 0 else {
            throw ResourceError.rejected("ogg_theora_frame_rate_invalid")
        }
        return (numerator, denominator)
    }

    // These two 1920x1080 steam loops and the two 960x540 snow
    // loops have 480 consecutive PTS at 1/60. The page/granule and
    // packet checks below still apply. Timing does not imply scaling support.
    package static let snowSteamSizes: [String: Int] = [
        "f9950fd6241c4badfe2d768614523fc938cca824dc0d872a6b69f98d05728658": 2_659_659,
        "961706d8dbb6fc1a751f4048fccd386410d6cebaee67bd9c571c330b0bdf18b4": 3_288_474
    ]

    package static let snowSixtyHzDigests: Set<String> = Set(snowSteamSizes.keys).union([
        // y05-01:11511. The full-size 480-frame loop fits the existing
        // clock budget. This does not change the host's 64 MiB decoder cap.
        "70a5e763481196e1224ed54ca34c24510eaf75f4d9ddec1ab918f0f2777a0b67",
        "065b015c4aafdac11855eb08e8d48a861ac7b8c552a594d8146508d0332a0015",
        "5da920b52d0f6bd46f0022356b502ccd7cc1f586557dcdfa6d8f7b1310de9809",
        "10d58507eadbdfb31a75c70133f917dbc80d6b855938382d54cf13e75f692b01",
        "076cddb7007199670d9abc5e8c225e60f00aefc471dc65a25ae92f8123dfbada",
        "935115cc7175d1144eb7d3d0d9b0c6d11ecc7ee83e233f7611ed37f093b9e8da",
        "e1bb7bf3dca4b7a09db02b591162a3a9a031b025ad21ecbaac2dc9acb1a631d7"
    ])

    // Timing only: these 1920x2700 streams have 300 consecutive 30 Hz
    // timestamps. This does not authorize decoding larger frame surfaces.
    private static let snowTallClockDigests: Set<String> = [
        "1d0b467ba3ca17bcdce0406401831322d4818b4bdb34536e61c5bbb1618476a8",
        "050db0f986d52e4c069175e71f068b15f8a90c0a437628f1d54238a90a42bbaa",
        "f18c0cc37da55eaa5da56e3172095f77d99eaece3efeb123d3df918fc29dcf36",
        "7e9f5f55f773270d8bdccbb3216845023a30ee5e6527fd639540d5a4fbb3c04c",
        "5d3abbedef87986cfb2fbc4836d46de481d5b2edf1a2ced52cf0861d0ce24d32",
        "d6175cb78ced229cf76f28a8afab85154c9df6369a825bdecbc6b74481b307e1",
        "a0142ab9cf338ed888a9cd2a5eef36b2aec717e5725a0a109b4ec99fd1c2cd3d",
        "5f21c1cfc840659f5cd943f7a3bcc1bcd31782bb68cbbbd1863acda75d600d40",
        "2efe6cedb39a7c12135243be7be34cf8e7ca37923673f3e946118b8b3e348f86",
        "77ee6ce23639404af2af0fb502084354cba163e9d8f804eaaef4712e95e3a6be",
        "c56834aa6214b2f33ff3fe523a6b53ecdcb44c4e5b3d84d99dbd2c9f194bb9a1",
    ]

    /// A bounded loop period for complete, single-stream Theora 3.2.1.
    /// Count frame packets and cross-check their page granules (Theora I, A.2).
    public static func standaloneTheoraDuration(_ data: Data) throws -> Int32 {
        let failure = ResourceError.rejected("standalone_theora_timing_outside_profile")
        // Match the repository OGV read budget. Packet, frame and page bounds below
        // apply independently to the standalone loop clock.
        let maximumFrames = 540
        guard data.count <= standaloneVideoByteLimit else { throw failure }
        let identification = try packetOffset(data, identification: Data([0x80]) + Data("theora".utf8),
                                              minimumPacket: 42, failure: "ogg_theora_identification_missing")
        let (width, height) = try theoraDimensions(data)
        let rate = try theoraFrameRate(data)
        let tallClock = width == 1920 && height == 2700 && rate.numerator == 30 &&
            snowTallClockDigests.contains(data.sha256Hex)
        guard identification == data.startIndex + 28,
              data[identification + 7..<identification + 10].elementsEqual([3, 2, 1]),
              rate.denominator == 1,
              rate.numerator == 30 || (rate.numerator == 60 && snowSixtyHzDigests.contains(data.sha256Hex)),
              (1...4096).contains(width), (1...4096).contains(height), width * height <= 4_194_304 || tallClock else {
            throw failure
        }
        let shift = Int(data[identification + 40] & 3) * 8 + Int(data[identification + 41] >> 5)
        let mask = (UInt64(1) << shift) - 1
        return try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let serial = bytes.loadUnaligned(fromByteOffset: 14, as: UInt32.self)
            var offset = 0
            var sequence: UInt32 = 0
            var packets = 0
            var continued = false
            var ended = false
            while offset < bytes.count {
                guard bytes.count - offset >= 27, sequence < 4096,
                      bytes[offset..<offset+4].elementsEqual([79, 103, 103, 83]), bytes[offset+4] == 0,
                      bytes.loadUnaligned(fromByteOffset: offset+14, as: UInt32.self) == serial,
                      UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset+18, as: UInt32.self)) == sequence else {
                    throw failure
                }
                let flags = bytes[offset+5]
                let count = Int(bytes[offset+26])
                let table = offset + 27
                guard !ended, flags & ~7 == 0, (flags & 1 != 0) == continued,
                      (flags & 2 != 0) == (sequence == 0), count > 0, count <= bytes.count - table else {
                    throw failure
                }
                let sizes = bytes[table..<table+count]
                let bodyLength = sizes.reduce(0) { $0 + Int($1) }
                let body = table + count
                guard bodyLength <= bytes.count - body,
                      sequence != 0 || (count == 1 && bodyLength == 42) else { throw failure }
                let completed = sizes.reduce(0) { $0 + ($1 < 255 ? 1 : 0) }
                packets += completed
                continued = bytes[body - 1] == 255
                let granule = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset+6, as: UInt64.self))
                guard packets <= maximumFrames + 3 else { throw failure }
                if completed == 0 {
                    guard granule == UInt64.max else { throw failure }
                } else if packets <= 3 {
                    guard granule == 0 else { throw failure }
                } else {
                    guard granule != UInt64.max, granule >> shift > 0,
                          (granule >> shift) + (granule & mask) == UInt64(packets - 3) else { throw failure }
                }
                ended = flags & 4 != 0
                offset = body + bodyLength
                sequence += 1
            }
            let frames = packets - 3
            guard ended, !continued, (30...maximumFrames).contains(frames), frames % 3 == 0 else { throw failure }
            let fps = Int(rate.numerator)
            guard (!tallClock || frames == 300), (fps == 30 || frames == 480), frames * 1000 % fps == 0 else { throw failure }
            return Int32(frames * 1000 / fps)
        }
    }

    private static func packetOffset(_ data: Data, identification: Data, minimumPacket: Int, failure: String) throws -> Int {
        let magic = Data("OggS".utf8)
        var start = data.startIndex
        let end = data.endIndex
        for _ in 0..<16 {
            guard end-start >= 27, data[start..<start+4].elementsEqual(magic),
                  data[start+4] == 0, data[start+5] & 2 != 0 else { break }
            let count = Int(data[start+26])
            let body = start+27+count
            guard body <= end, count > 0 else { break }
            let size = data[start+27..<body].reduce(0) { $0+Int($1) }
            guard size <= end-body else { break }
            if Int(data[start+27]) >= minimumPacket,
               data[body..<body+identification.count].elementsEqual(identification) { return body }
            start = body+size
        }
        throw ResourceError.rejected(failure)
    }
}
