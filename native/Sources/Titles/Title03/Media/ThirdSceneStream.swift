import CoreGraphics
import Darwin
import Foundation
import MangekyouCore

/// Scene textures follow the V11 sequential decoder design. V5 selects
/// the timeline by the bound movie digest, independently of the .b layer.
/// The decoder retains one display frame and never writes source pixels.
package final class ThirdSceneStream: @unchecked Sendable {
    package struct Timing: Decodable, Sendable {
        package let rate: Int64
        package let frames: Int64
        let holds: Int64
    }
    package static func readTimings() throws -> [String: Timing] {
        let folder = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources")
        let bytes = try SafeDirectory(folder).read("ThirdMovies.json", limit: 16384)
        guard bytes.sha256Hex == "8312f6c9a16f9be03e2971f805a78f964db613f1778a91d083c84854a863fe89" else {
            throw ResourceError.rejected("third_scene_clock_identity")
        }
        return try JSONDecoder().decode([String: Timing].self, from: bytes)
    }

    package static let stopMovie = "42ee07f031e7ba190a6bb7d9a81e3205326f411586ad03e592b5debcf791be0a"
    package static let boundPlayers: Set<String> = [
        stopMovie,
        "aee7acfaee8940b46ef3c411ac574bf842ae3ef456554ab9959bf6c03321b8af",
        "5b6bcbd4be353a63bf17a9e5c728abb1dcc3f1a0c11b451b2dccaf7e6330bd55",
        "2a8b3871e92c6ca15362263b8ac41f2eab6fa4e652b8c55f5f698f7f84551033"
    ]

    package static func movie(for layer: ScriptMachine.StaticImageLayer) -> ScriptLocation? {
        guard layer.selectedMember == 0, layer.motionElapsedTicks != nil, !layer.requiresThirdTransform else { return nil }
        if let texture = layer.boundTextureLocations[0], boundPlayers.contains(layer.resource.sourceSHA256),
           texture.sourceFile.lowercased().hasSuffix(".ogv") { return texture }
        if layer.isTheoraResource && layer.boundTextureLocations.isEmpty { return layer.resource }
        return nil
    }

    private let source: ScriptLocation
    private let assets: SafeDirectory
    private let ffmpeg: URL
    package let frames: Int64
    package let frameRate: Int64
    private let tailHolds: Int64
    package let width = 1280, height = 720
    private let space: CGColorSpace
    private let lock = NSLock()
    private var process: Process?
    private var reader: FileHandle?
    private var done: DispatchSemaphore?
    private var next: Int64 = 0
    private var lastIndex: Int64?
    private var lastFrame: CGImage?
    private var activity: NSObjectProtocol?
    private var frameBytes: Int { width * height * 4 }

    package init(_ source: ScriptLocation, timing: Timing, assets: SafeDirectory, ffmpeg: URL) throws {
        let bytes = try assets.read(source.sourceFile, limit: 32 * 1024 * 1024)
        let size = try ScriptMovieHeader.theoraDimensions(bytes)
        let rate = try ScriptMovieHeader.theoraFrameRate(bytes)
        guard source.sourceFile.hasPrefix("data3.pack/"), source.byteOffset == 0,
              source.byteLength == bytes.count, source.sourceSHA256 == source.rangeSHA256,
              bytes.sha256Hex == source.sourceSHA256, size.0 == width, size.1 == height,
              rate.denominator == 1, [24, 30].contains(timing.rate), rate.numerator == UInt32(timing.rate),
              (1...600).contains(timing.frames), (0..<timing.frames).contains(timing.holds), let color = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw ResourceError.rejected("third_scene_movie_unverified")
        }
        self.source = source
        self.assets = assets
        self.ffmpeg = ffmpeg
        self.frames = timing.frames
        tailHolds = timing.holds
        self.frameRate = timing.rate
        self.space = color
    }

    package func index(for layer: ScriptMachine.StaticImageLayer) -> Int64 {
        let ticks = max(0, Int64(layer.standaloneVideoLayerTicks ?? layer.motionElapsedTicks ?? 0))
        if layer.resource.sourceSHA256 == Self.stopMovie {
            return min(frames - 1, min(ticks, 8000) * frameRate / 1000)
        }
        let slot = ticks * frameRate / 1000
        return Self.boundPlayers.contains(layer.resource.sourceSHA256) ? min(frames - 1, slot) : slot % frames
    }

    deinit { stop() }

    package func stop() {
        lock.lock()
        defer { lock.unlock() }
        setClockActive(false)
        reset()
    }

    private func setClockActive(_ active: Bool) {
        if active && activity == nil {
            // Scope the activity to an advancing texture, without inhibiting
            // system sleep or changing the user's power configuration.
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                             reason: "Presenting animated scene textures")
        } else if !active, let token = activity {
            ProcessInfo.processInfo.endActivity(token)
            activity = nil
        }
    }

    private func reset() {
        try? reader?.close()
        reader = nil
        if let process, process.isRunning {
            process.terminate()
            if done?.wait(timeout:.now() + .milliseconds(500)) == .timedOut, process.isRunning {
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
            }
        }
        process = nil
        done = nil
        next = 0
    }

    private func start(from index: Int64) throws {
        let worker = Process()
        let output = Pipe()
        worker.executableURL = ffmpeg
        ThirdDecoder.configure(worker, ffmpeg: ffmpeg)
        // Theora represents repeated images by timestamps. Resolve its
        // presentation slots before trimming an arbitrary saved seek.
        // The cadence table counts validated zero-byte Theora packets.
        // They repeat the last coded picture without an additional PTS.
        let tail = tailHolds > 0 ? ",tpad=stop_mode=clone:stop=\(tailHolds)" : ""
        let timeline = "fps=fps=\(frameRate):start_time=0:round=near\(tail),trim=start_frame=\(index)"
        worker.arguments = ["-nostdin","-v","error","-xerror","-protocol_whitelist","fd",
            "-threads","1","-fd","0","-i","fd:","-an","-map","0:v:0","-filter_threads","1",
            "-vf",timeline,"-fps_mode","passthrough","-frames:v",String(frames-index),
            "-pix_fmt","rgba","-threads:v","1","-f","rawvideo","pipe:1"]
        let completion = DispatchSemaphore(value:0)
        worker.terminationHandler = { _ in completion.signal() }
        worker.standardError = FileHandle.nullDevice
        worker.standardOutput = output
        try assets.withFile(source.sourceFile) { fd, count in
            guard count == source.byteLength,
                  try SafeDirectory.movieSHA256(fd:fd,size:count) == source.sourceSHA256 else {
                throw ResourceError.rejected("third_scene_reopen_changed")
            }
            worker.standardInput = FileHandle(fileDescriptor:fd,closeOnDealloc:false)
            try worker.run()
        }
        next = index
        process = worker
        done = completion
        reader = output.fileHandleForReading
    }

    private func readFrame(until deadline: UInt64) throws -> Data {
        guard let reader else { throw ResourceError.rejected("third_scene_stream_closed") }
        var data = Data(count:frameBytes)
        try data.withUnsafeMutableBytes { bytes in
            var p = pollfd(fd:reader.fileDescriptor,events:Int16(POLLIN),revents:0)
            var cursor = 0
            while cursor < bytes.count {
                try Task.checkCancellation()
                guard DispatchTime.now().uptimeNanoseconds < deadline else {
                    throw ResourceError.rejected("third_scene_frame_timeout")
                }
                let ready = Darwin.poll(&p,1,200)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                guard ready > 0, (p.revents & Int16(POLLNVAL | POLLERR)) == 0 else {
                    throw ResourceError.rejected("third_scene_pipe_error")
                }
                let n = Darwin.read(p.fd,bytes.baseAddress!.advanced(by:cursor),bytes.count - cursor)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw ResourceError.rejected("third_scene_frame_truncated") }
                cursor += n
            }
        }
        next += 1
        return data
    }

    package func frame(at index: Int64, advancing: Bool) throws -> CGImage {
        lock.lock()
        defer { lock.unlock() }
        guard (0..<frames).contains(index) else { throw ResourceError.rejected("third_scene_frame_index") }
        do {
            setClockActive(advancing)
            if index == lastIndex, let lastFrame { return lastFrame }
            if index < next || index - next > frameRate { reset() }
            if reader == nil { try start(from:index) }
            let deadline = DispatchTime.now().uptimeNanoseconds + 12_000_000_000
            while next < index { _ = try readFrame(until:deadline) }
            let rgba = try readFrame(until:deadline)
            if next == frames {
                guard done?.wait(timeout:.now() + 3) == .success, process?.terminationStatus == 0 else {
                    throw ResourceError.rejected("third_scene_video_exit")
                }
                reset()
            }
            guard let provider = CGDataProvider(data:rgba as CFData),
                  let image = CGImage(width:width, height:height, bitsPerComponent:8, bitsPerPixel:32,
                    bytesPerRow:width*4, space:space, bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider:provider, decode:nil, shouldInterpolate:true, intent:.defaultIntent) else {
                throw ResourceError.rejected("third_scene_display")
            }
            lastIndex = index
            lastFrame = image
            return image
        } catch {
            setClockActive(false)
            reset()
            throw error
        }
    }
}
