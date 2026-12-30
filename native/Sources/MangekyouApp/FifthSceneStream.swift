import CoreGraphics
import Darwin
import Foundation
import MangekyouCore

/// Fifth-title Theora sequences are 4:4:4. Feed the compositor directly
/// from one sequential decoder per active clip, without an H.264 round trip.
/// A caller may retain a frame. The decoder retains no earlier pixel buffers.
final class FifthSceneStream: @unchecked Sendable {
    private let source: ScriptLocation
    private let assets: SafeDirectory
    private let ffmpeg: URL
    let frames: Int64
    let frameRate: Int64
    let width: Int
    let height: Int
    private let second: SecondClip?
    private let space: CGColorSpace
    private let embeddedFile: FileHandle?
    private let lock = NSLock()
    // All mutable state and the read descriptor are protected by lock.
    private var process: Process?
    private var reader: FileHandle?
    private var done: DispatchSemaphore?
    private var next: Int64 = 0
    private var frameBytes: Int { width * height * 4 }

    init(_ source: ScriptLocation, assets: SafeDirectory, ffmpeg: URL,
         embedded: (offset:Int,length:Int,sha256:String)? = nil, firstTitle: Bool = false,
         second: SecondClip? = nil) throws {
        let container = try assets.read(source.sourceFile, limit: ScriptMovieHeader.standaloneVideoByteLimit)
        guard source.byteOffset == 0, source.byteLength == container.count,
              source.sourceSHA256 == source.rangeSHA256, container.sha256Hex == source.sourceSHA256,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw ResourceError.rejected("fifth_scene_movie_source_changed")
        }
        let bytes: Data
        self.second = second
        if let member = second {
            guard !firstTitle, embedded == nil, source.sourceFile.hasPrefix("data3.pack/image/"),
                  source.sourceFile.hasSuffix(".b"), member.offset > 0, member.bytes > 0,
                  member.offset <= container.count-member.bytes else {
                throw ResourceError.rejected("second_video_range")
            }
            bytes = container.subdata(in:member.offset..<(member.offset+member.bytes))
            guard bytes.sha256Hex == member.sha else { throw ResourceError.rejected("second_video_identity") }
            embeddedFile = try Self.privateInput(bytes)
        } else if let part = embedded {
            guard source.sourceSHA256 == "5f4b9bacbe549982b734330d89648bb41bcdbadbbfb7ea136ad3eb59d1d47af0",
                  part.offset == 5_612_531, part.length == 3_299_259, part.offset + part.length <= container.count,
                  part.sha256 == "5a9a7153d6fb4b1de8052f83ac659e2ddfcef65e9deab04852773262d4351407" else {
                throw ResourceError.rejected("fifth_title_stream_member")
            }
            bytes = container.subdata(in:part.offset..<(part.offset+part.length))
            guard bytes.sha256Hex == part.sha256 else { throw ResourceError.rejected("fifth_title_stream_digest") }
            embeddedFile = try Self.privateInput(bytes)
        } else {
            let acceptedPath = firstTitle
                ? (source.sourceFile.hasPrefix("data1.pack/image/") || source.sourceFile == "movie/万華鏡.ogv")
                : source.sourceFile.hasPrefix("data3.pack/")
            guard acceptedPath, source.sourceFile.hasSuffix(".ogv") else {
                throw ResourceError.rejected("fifth_scene_movie_path")
            }
            bytes = container
            embeddedFile = nil
        }
        let (w,h) = try ScriptMovieHeader.theoraDimensions(bytes)
        let rate = try ScriptMovieHeader.theoraFrameRate(bytes)
        frameRate = firstTitle ? 24 : 30
        if let member = second {
            guard w == member.width, h == member.height, w <= 1280, h <= 720,
                  rate.numerator == member.numerator, rate.denominator == member.denominator,
                  (1...3200).contains(member.frames) else { throw ResourceError.rejected("second_clip_geometry") }
        } else {
            guard w == 1280, [720,1440].contains(h), rate.numerator == frameRate, rate.denominator == 1 else {
                throw ResourceError.rejected("fifth_scene_movie_geometry")
            }
        }
        let count: Int64
        if let second { count = second.frames }
        else if firstTitle {
            let timing = try ScriptMovieHeader.theoraVideoTiming(bytes)
            guard embedded == nil, h == 720, (1...720).contains(timing.frameCount) else {
                throw ResourceError.rejected("first_scene_video_bounds")
            }
            count = timing.frameCount
        } else if embedded != nil {
            guard h == 720 else { throw ResourceError.rejected("fifth_title_stream_dimensions") }
            count = 300
        } else if source.sourceSHA256 == "0e4e9364c1b179729a6d0357e3b1c57910e36022c6dacdbd83d12a97dbc429fa" {
            count = 1349
        } else {
            let ticks = try ScriptMovieHeader.standaloneTheoraDuration(bytes, allowsVorbis:true)
            count = Int64((Double(ticks) * 30 / 1000).rounded())
            guard (30...540).contains(count) else { throw ResourceError.rejected("fifth_scene_movie_clock") }
        }
        self.source = source
        self.assets = assets
        self.ffmpeg = ffmpeg
        self.space = space
        frames = count
        width = w
        height = h
    }

    // An anonymous descriptor keeps the small embedded track seekable
    // across title loops. It is closed with the owning scene, even on errors.
    private static func privateInput(_ data: Data) throws -> FileHandle {
        guard let file = Darwin.tmpfile() else { throw ResourceError.system("fifth_stream_temp",errno) }
        defer { fclose(file) }
        let descriptor = fcntl(fileno(file), F_DUPFD_CLOEXEC, 3)
        guard descriptor >= 0 else { throw ResourceError.system("fifth_stream_duplicate",errno) }
        let handle = FileHandle(fileDescriptor:descriptor,closeOnDealloc:true)
        try handle.write(contentsOf:data)
        try handle.seek(toOffset:0)
        return handle
    }

    deinit { stop() }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        reset()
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
        FifthMediaTools.configure(worker, decoder:ffmpeg)
        // Theora represents repeated images by timestamps. Resolve its
        // presentation slots before trimming an arbitrary saved seek.
        let timeline = second == nil ? "fps=fps=\(frameRate):start_time=0:round=near,trim=start_frame=\(index)"
            : "trim=start_frame=\(index)"
        worker.arguments = ["-nostdin","-v","error","-xerror","-protocol_whitelist","fd",
            "-threads","1","-fd","0","-i","fd:","-an","-map","0:v:0","-filter_threads","1",
            "-vf",timeline,"-fps_mode","passthrough","-frames:v",String(frames-index),
            "-pix_fmt","rgba","-threads:v","1","-f","rawvideo","pipe:1"]
        let completion = DispatchSemaphore(value:0)
        worker.terminationHandler = { _ in completion.signal() }
        worker.standardError = FileHandle.nullDevice
        worker.standardOutput = output
        if let handle = embeddedFile {
            try handle.seek(toOffset:0)
            worker.standardInput = handle
            try worker.run()
        } else {
            try assets.withFile(source.sourceFile) { fd, count in
                guard count == source.byteLength,
                      try SafeDirectory.movieSHA256(fd:fd,size:count) == source.sourceSHA256 else {
                    throw ResourceError.rejected("fifth_scene_reopen_changed")
                }
                worker.standardInput = FileHandle(fileDescriptor:fd,closeOnDealloc:false)
                try worker.run()
            }
        }
        next = index
        process = worker
        done = completion
        reader = output.fileHandleForReading
    }

    private func readFrame(until deadline: UInt64) throws -> Data {
        guard let reader else { throw ResourceError.rejected("fifth_scene_stream_closed") }
        var data = Data(count:frameBytes)
        try data.withUnsafeMutableBytes { bytes in
            var p = pollfd(fd:reader.fileDescriptor,events:Int16(POLLIN),revents:0)
            var cursor = 0
            while cursor < bytes.count {
                try Task.checkCancellation()
                guard DispatchTime.now().uptimeNanoseconds < deadline else {
                    throw ResourceError.rejected("fifth_scene_frame_timeout")
                }
                let ready = Darwin.poll(&p,1,200)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                guard ready > 0, (p.revents & Int16(POLLNVAL | POLLERR)) == 0 else {
                    throw ResourceError.rejected("fifth_scene_pipe_error")
                }
                let n = Darwin.read(p.fd,bytes.baseAddress!.advanced(by:cursor),bytes.count - cursor)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw ResourceError.rejected("fifth_scene_frame_truncated") }
                cursor += n
            }
        }
        next += 1
        return data
    }

    func frame(at index: Int64) throws -> CGImage {
        lock.lock()
        defer { lock.unlock() }
        guard (0..<frames).contains(index) else { throw ResourceError.rejected("fifth_scene_frame_index") }
        do {
            if index < next || index - next > 30 { reset() }
            if reader == nil { try start(from:index) }
            let deadline = DispatchTime.now().uptimeNanoseconds + 30_000_000_000
            while next < index { _ = try readFrame(until:deadline) }
            let rgba = try readFrame(until:deadline)
            if next == frames {
                guard done?.wait(timeout:.now() + 3) == .success, process?.terminationStatus == 0 else {
                    throw ResourceError.rejected("fifth_scene_video_exit")
                }
                reset()
            }
            guard let provider = CGDataProvider(data:rgba as CFData),
                  let image = CGImage(width:width, height:height, bitsPerComponent:8, bitsPerPixel:32,
                    bytesPerRow:width*4, space:space, bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider:provider, decode:nil, shouldInterpolate:true, intent:.defaultIntent) else {
                throw ResourceError.rejected("fifth_scene_display")
            }
            return image
        } catch {
            reset()
            throw error
        }
    }
}
