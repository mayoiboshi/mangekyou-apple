import Foundation

public enum ScriptMovieHeader {
    package static let standaloneVideoByteLimit = 64 * 1024 * 1024

    /// PCM sample boundary from a single, complete Vorbis logical stream.
    /// The final Ogg granule is retained in samples, avoiding rounded duration text.
    package struct VorbisFrameExtent: Sendable, Equatable {
        package let frames: Int64
        package let sampleRate: Int32
        package var seconds: Double { Double(frames) / Double(sampleRate) }
    }

    package static func vorbisFrameExtent(_ data: Data) throws -> VorbisFrameExtent {
        let failure = ResourceError.rejected("vorbis_sample_extent_outside_profile")
        guard data.count <= 16 * 1024 * 1024 else { throw failure }
        let identification = try packetOffset(data, identification: Data([1]) + Data("vorbis".utf8),
                                              minimumPacket: 30, failure: "ogg_vorbis_identification_missing")
        guard identification + 30 <= data.endIndex else { throw failure }
        return try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let rate = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: identification + 12, as: UInt32.self))
            guard UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: identification + 7, as: UInt32.self)) == 0,
                  bytes[identification + 11] > 0, bytes[identification + 29] & 1 == 1,
                  (8_000...192_000).contains(rate) else { throw failure }
            var offset = 0, pages = 0
            var serial: UInt32?, previousGranule: UInt64 = 0
            var continued = false, ended = false
            while offset < bytes.count {
                guard !ended, pages < 65_536, bytes.count - offset >= 27,
                      bytes[offset..<(offset + 4)].elementsEqual([79, 103, 103, 83]), bytes[offset + 4] == 0 else { throw failure }
                let flags = bytes[offset + 5]
                let pageSerial = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 14, as: UInt32.self))
                let sequence = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 18, as: UInt32.self))
                let granule = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 6, as: UInt64.self))
                let count = Int(bytes[offset + 26]), table = offset + 27
                guard flags & ~UInt8(7) == 0, sequence == UInt32(pages), count > 0,
                      count <= bytes.count - table, (flags & 1 != 0) == continued,
                      pages == 0 ? flags & 2 != 0 : flags & 2 == 0 else { throw failure }
                if let serial { guard serial == pageSerial else { throw failure } } else { serial = pageSerial }
                let body = table + count
                let length = bytes[table..<body].reduce(0) { $0 + Int($1) }
                guard length <= bytes.count - body else { throw failure }
                continued = bytes[body - 1] == 255
                if granule != UInt64.max {
                    guard granule >= previousGranule else { throw failure }
                    previousGranule = granule
                }
                ended = flags & 4 != 0
                if ended {
                    guard !continued, granule != UInt64.max, granule > 0,
                          granule <= UInt64(rate) * 600 else { throw failure }
                }
                offset = body + length
                pages += 1
            }
            guard ended, let frames = Int64(exactly: previousGranule) else { throw failure }
            return VorbisFrameExtent(frames: frames, sampleRate: Int32(rate))
        }
    }

    static func validateVorbis(_ data: Data) throws {
        _ = try packetOffset(data, identification: Data([0x01]) + Data("vorbis".utf8), minimumPacket: 30,
                     failure: "ogg_vorbis_identification_missing")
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

    /// A bounded loop period for complete Theora 3.2.1.
    /// Count frame packets and cross-check their page granules (Theora I, A.2).
    public static func standaloneTheoraDuration(_ data: Data) throws -> Int32 {
        try standaloneTheoraDuration(data, allowsVorbis: false)
    }

    package static func standaloneTheoraDuration(_ data: Data, allowsVorbis: Bool) throws -> Int32 {
        let failure = ResourceError.rejected("standalone_theora_timing_outside_profile")
        // Match the repository OGV read budget. Packet, frame and page bounds below
        // apply independently to the standalone loop clock.
        let maximumFrames = 540
        guard data.count <= standaloneVideoByteLimit else { throw failure }
        let identification = try packetOffset(data, identification: Data([0x80]) + Data("theora".utf8),
                                              minimumPacket: 42, failure: "ogg_theora_identification_missing")
        let (width, height) = try theoraDimensions(data)
        let rate = try theoraFrameRate(data)
        guard identification == data.startIndex + 28,
              data[identification + 7..<identification + 10].elementsEqual([3, 2, 1]),
              rate.numerator == 30, rate.denominator == 1,
              (1...4096).contains(width), (1...4096).contains(height), width * height <= 4_194_304 else {
            throw failure
        }
        let shift = Int(data[identification + 40] & 3) * 8 + Int(data[identification + 41] >> 5)
        let mask = (UInt64(1) << shift) - 1
        return try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let videoSerial = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 14, as: UInt32.self))
            var offset = 0
            var pageCount = 0
            var video = OggTrack()
            var audioSerial: UInt32?
            var audio = OggTrack()
            while offset < bytes.count {
                guard bytes.count - offset >= 27, pageCount < 4096,
                      bytes[offset..<offset+4].elementsEqual([79, 103, 103, 83]), bytes[offset+4] == 0 else {
                    throw failure
                }
                let serial = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset+14, as: UInt32.self))
                let sequence = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset+18, as: UInt32.self))
                let flags = bytes[offset+5]
                let count = Int(bytes[offset+26])
                let table = offset + 27
                guard count > 0, count <= bytes.count - table else { throw failure }
                let sizes = bytes[table..<table+count]
                let bodyLength = sizes.reduce(0) { $0 + Int($1) }
                let body = table + count
                guard bodyLength <= bytes.count - body else { throw failure }
                let completed = sizes.reduce(0) { $0 + ($1 < 255 ? 1 : 0) }
                let continuesPacket = bytes[body - 1] == 255
                let granule = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset+6, as: UInt64.self))
                if serial == videoSerial {
                    guard sequence != 0 || (count == 1 && bodyLength == 42),
                          video.consume(sequence: sequence, flags: flags, completed: completed,
                                        continuesPacket: continuesPacket, granule: granule),
                          video.packets <= maximumFrames + 3 else { throw failure }
                    if completed > 0 && video.packets > 3 {
                        guard granule != UInt64.max, granule >> shift > 0,
                              (granule >> shift) + (granule & mask) == UInt64(video.packets - 3) else { throw failure }
                    }
                } else {
                    guard allowsVorbis else { throw failure }
                    if audioSerial == nil {
                        // A multiplexed file declares both tracks before their remaining headers.
                        guard pageCount == 1, sequence == 0, count == 1, bodyLength == 30,
                              bytes[body..<body+7].elementsEqual([0x01, 0x76, 0x6f, 0x72, 0x62, 0x69, 0x73]),
                              bytes.loadUnaligned(fromByteOffset: body+7, as: UInt32.self) == 0,
                              bytes[body+11] > 0, bytes.loadUnaligned(fromByteOffset: body+12, as: UInt32.self) != 0,
                              bytes[body+29] & 1 != 0 else { throw failure }
                        audioSerial = serial
                    }
                    guard serial == audioSerial,
                          audio.consume(sequence: sequence, flags: flags, completed: completed,
                                        continuesPacket: continuesPacket, granule: granule) else { throw failure }
                }
                offset = body + bodyLength
                pageCount += 1
            }
            let frames = video.packets - 3
            guard video.ended, !video.continued, (30...maximumFrames).contains(frames),
                  audioSerial != nil || frames % 3 == 0,
                  audioSerial == nil || (audio.ended && !audio.continued && audio.packets > 3) else { throw failure }
            return Int32(frames * 1000 / 30)
        }
    }

    /// Reads exact frame count and duration (ms) from a multi-stream Ogg Theora 3.2.1 bitstream.
    public static func theoraVideoTiming(_ data: Data) throws -> (durationTicks: Int32, frameCount: Int64) {
        let failure = ResourceError.rejected("theora_video_timing_outside_profile")
        guard !data.isEmpty, data.count <= 64 * 1024 * 1024 else { throw failure }
        return try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var offset = 0
            var pageCount = 0
            var theoraSerial: UInt32?
            var shift = 0
            var fpsNum: UInt32 = 0
            var fpsDen: UInt32 = 0
            var lastGranule: UInt64 = 0
            var theoraEnded = false
            while offset < bytes.count {
                guard pageCount < 131_072, bytes.count - offset >= 27,
                      bytes[offset..<offset + 4].elementsEqual([79, 103, 103, 83]),
                      bytes[offset + 4] == 0 else {
                    throw failure
                }
                pageCount += 1
                let flags = bytes[offset + 5]
                let segCount = Int(bytes[offset + 26])
                let table = offset + 27
                guard flags & ~7 == 0, segCount >= 0, segCount <= bytes.count - table else {
                    throw failure
                }
                var bodyLength = 0
                for idx in table..<(table + segCount) {
                    bodyLength += Int(bytes[idx])
                }
                let body = table + segCount
                guard bodyLength <= bytes.count - body else { throw failure }
                let serial = bytes.loadUnaligned(fromByteOffset: offset + 14, as: UInt32.self)
                if flags & 2 != 0, bodyLength >= 42,
                   bytes[body..<(body + 7)].elementsEqual([0x80, 116, 104, 101, 111, 114, 97]) {
                    guard theoraSerial == nil,
                          bytes[(body + 7)..<(body + 10)].elementsEqual([3, 2, 1]) else {
                        throw failure
                    }
                    func bigEndianUInt32(_ rel: Int) -> UInt32 {
                        (0..<4).reduce(UInt32(0)) { ($0 << 8) | UInt32(bytes[body + rel + $1]) }
                    }
                    fpsNum = bigEndianUInt32(22)
                    fpsDen = bigEndianUInt32(26)
                    shift = Int(bytes[body + 40] & 3) * 8 + Int(bytes[body + 41] >> 5)
                    guard fpsNum > 0, fpsDen > 0, shift <= 31 else { throw failure }
                    theoraSerial = serial
                }
                if let theoraSerial, serial == theoraSerial {
                    let granule = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 6, as: UInt64.self))
                    if granule != UInt64.max, granule > 0 {
                        lastGranule = granule
                    }
                    if flags & 4 != 0 {
                        theoraEnded = true
                    }
                }
                offset = body + bodyLength
            }
            guard offset == bytes.count, theoraSerial != nil, theoraEnded, lastGranule > 0 else {
                throw failure
            }
            let mask = (UInt64(1) << shift) - 1
            let frames = (lastGranule >> shift) + (lastGranule & mask)
            guard frames > 0, frames <= UInt64(Int64.max / 1000) else { throw failure }
            let frameCount = Int64(frames)
            let (msNum, overflow) = (frameCount * 1000).multipliedReportingOverflow(by: Int64(fpsDen))
            guard !overflow else { throw failure }
            let durationMs = msNum / Int64(fpsNum)
            guard (1...Int64(Int32.max)).contains(durationMs) else { throw failure }
            return (Int32(durationMs), frameCount)
        }
    }

    private struct OggTrack {
        var sequence: UInt32 = 0
        var packets = 0
        var continued = false
        var ended = false
        var lastGranule: UInt64 = 0

        mutating func consume(sequence: UInt32, flags: UInt8, completed: Int,
                              continuesPacket: Bool, granule: UInt64) -> Bool {
            guard sequence == self.sequence, !ended, flags & ~7 == 0,
                  (flags & 1 != 0) == continued, (flags & 2 != 0) == (sequence == 0) else { return false }
            let packetCount = packets + completed
            if completed == 0 {
                guard granule == UInt64.max else { return false }
            } else {
                guard granule != UInt64.max, granule >= lastGranule,
                      packetCount > 3 || granule == 0 else { return false }
                lastGranule = granule
            }
            self.sequence += 1
            packets = packetCount
            continued = continuesPacket
            ended = flags & 4 != 0
            return true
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
