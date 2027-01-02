import AVFoundation
import CoreGraphics
import Foundation
import MangekyouCore
import MangekyouMedia

struct PadSound: Sendable {
    struct Playback: Sendable, Equatable {
        let source: ScriptLocation
        let step: Int
    }
    let data: Data
    let channel: UInt64
    let repeats: Int
    let seek: Double
    let gain: Float
    var playback: Playback?
    var preserve = false
    var startPaused = false
    var duration: Double?
}

struct PadAudioState: Sendable {
    let active: Set<UInt64>
    let categories: [UInt64: Int32]
    let levels: [UInt64: Int32]
    let volumes: [UInt64: ScriptMachine.SoundControlChange]
    let pans: [UInt64: ScriptMachine.SoundControlChange]
    var previewGain: Int32?
    var musicRoom = false
}

private struct StereoChunk: Sendable {
    var left = [Float](repeating: 0, count: 8192)
    var right = [Float](repeating: 0, count: 8192)
    var frames = 0
}

// The handle never escapes its decoding actor. NSData pins the storage
// borrowed by the C reader until the last scheduled buffer is retired.
private final class VorbisHandle {
    private let source: NSData
    private(set) var handle: OpaquePointer
    let rate: Double

    init(_ bytes: Data) throws {
        source = bytes as NSData
        guard let opened = mg_audio_open(source.bytes, source.length) else {
            throw ResourceError.rejected("ipad_vorbis_header")
        }
        handle = opened
        rate = Double(mg_audio_rate(opened))
    }

    func restart() throws {
        guard let next = mg_audio_open(source.bytes, source.length) else {
            throw ResourceError.rejected("ipad_vorbis_loop")
        }
        mg_audio_close(handle)
        handle = next
    }

    deinit { mg_audio_close(handle) }
}

private actor PadVorbis {
    private let decoder: VorbisHandle
    private var repeats: Int
    private var skip: Int
    private var hasSamples = false
    nonisolated let rate: Double

    init(_ sound: PadSound) throws {
        let decoder = try VorbisHandle(sound.data)
        self.decoder = decoder
        rate = decoder.rate
        repeats = sound.repeats
        guard sound.seek.isFinite, (0...3600).contains(sound.seek) else {
            throw ResourceError.rejected("ipad_vorbis_seek")
        }
        skip = Int(sound.seek * decoder.rate)
    }

    func next() throws -> StereoChunk? {
        var chunk = StereoChunk()
        while true {
            try Task.checkCancellation()
            let count = skip > 0 ? min(skip, chunk.left.count) : chunk.left.count
            let n = Int(mg_audio_read(decoder.handle, &chunk.left, &chunk.right, Int32(count)))
            guard n >= 0 else { throw ResourceError.rejected("ipad_vorbis_data") }
            if n == 0 {
                guard hasSamples, skip == 0 else { throw ResourceError.rejected("ipad_vorbis_empty") }
                guard repeats != 0 else { return nil }
                if repeats > 0 { repeats -= 1 }
                try decoder.restart()
                hasSamples = false
                continue
            }
            hasSamples = true
            if skip > 0 {
                skip -= n
                continue
            }
            chunk.frames = n
            return chunk
        }
    }
}

@MainActor final class PadMixer {
    static let movieChannel = UInt64.max
    nonisolated static let previewChannel = UInt64.max / 3
    nonisolated static let cueChannel = UInt64.max / 3 + 1
    private let engine = AVAudioEngine()
    private var voices: [UInt64: Voice] = [:]
    private var suspended = false
    private var pausedPositions: [UInt64: Double] = [:]
    private var activated = false
    #if DEBUG
    var activeGameGain: Float? {
        voices.filter { ![Self.movieChannel, Self.cueChannel, Self.previewChannel].contains($0.key) }
            .map { $0.value.node.volume }.max()
    }
    #endif

    @MainActor private final class Voice {
        let node = AVAudioPlayerNode()
        let reader: PadVorbis
        let original: PadSound
        let format: AVAudioFormat
        let ended: @MainActor (UInt64, Error?) -> Void
        let startOffset: Double
        var channel: UInt64
        var heldPosition: Double?
        var position: Double {
            if let heldPosition { return heldPosition }
            guard let time = node.lastRenderTime, let play = node.playerTime(forNodeTime: time),
                  play.sampleRate > 0 else { return startOffset }
            return startOffset + Double(max(0, play.sampleTime)) / play.sampleRate
        }
        var volumeRamp: Task<Void, Never>?
        var panRamp: Task<Void, Never>?
        var inFlight = 0
        var eof = false
        var pumping = false
        var task: Task<Void, Never>?

        init(_ sound: PadSound, completion: @escaping @MainActor (UInt64, Error?) -> Void) throws {
            original = sound
            channel = sound.channel
            reader = try PadVorbis(sound)
            guard let format = AVAudioFormat(standardFormatWithSampleRate: reader.rate, channels: 2) else {
                throw ResourceError.rejected("ipad_pcm_format")
            }
            self.format = format
            ended = completion
            startOffset = sound.seek
            if sound.startPaused { heldPosition = sound.seek }
            node.volume = min(1, max(0, sound.gain))
        }
    }

    func play(_ sound: PadSound, onEnd: @escaping @MainActor (UInt64, Error?) -> Void) async throws {
        let channel = sound.channel
        if sound.preserve, let playback = sound.playback, let current = voices[channel],
           current.original.playback == playback {
            current.volumeRamp?.cancel()
            current.volumeRamp = nil
            current.heldPosition = nil
            current.node.volume = min(1, max(0, sound.gain))
            if !suspended && !current.node.isPlaying { current.node.play() }
            PadDiagnostics.event("resumeTrack")
            return
        }
        let voice = try Voice(sound, completion: onEnd)
        guard let first = try await voice.reader.next() else { throw ResourceError.rejected("ipad_pcm_empty") }
        try Task.checkCancellation()
        if !activated {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.ambient)
            try session.setActive(true)
            activated = true
        }
        stop(channel)
        engine.attach(voice.node)
        engine.connect(voice.node, to: engine.mainMixerNode, format: voice.format)
        engine.mainMixerNode.outputVolume = PadDiagnostics.silent ? 0 : 1
        voices[channel] = voice
        do {
            if !engine.isRunning && !suspended { try engine.start() }
            try schedule(first, voice)
            if !suspended && voice.heldPosition == nil { voice.node.play() }
            fill(voice)
            PadDiagnostics.event("audioStart", ["sampleRate": Int(voice.reader.rate), "frames": first.frames])
        } catch {
            stop(channel)
            throw error
        }
    }

    private func schedule(_ chunk: StereoChunk, _ voice: Voice) throws {
        let length = AVAudioFrameCount(chunk.frames)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: voice.format, frameCapacity: length),
              let channels = buffer.floatChannelData else { throw ResourceError.rejected("ipad_pcm_buffer") }
        buffer.frameLength = length
        chunk.left.withUnsafeBufferPointer { channels[0].update(from: $0.baseAddress!, count: chunk.frames) }
        chunk.right.withUnsafeBufferPointer { channels[1].update(from: $0.baseAddress!, count: chunk.frames) }
        voice.inFlight += 1
        voice.node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self, weak voice] _ in
            Task { @MainActor in
                guard let self, let voice, self.voices[voice.channel] === voice else { return }
                voice.inFlight -= 1
                self.fill(voice)
            }
        }
    }

    private func fill(_ voice: Voice) {
        guard !voice.pumping else { return }
        if voice.eof {
            if voice.inFlight == 0 { stop(voice.channel); voice.ended(voice.channel, nil) }
            return
        }
        voice.pumping = true
        voice.task = Task { @MainActor [weak self, weak voice] in
            guard let self, let voice else { return }
            defer { voice.pumping = false }
            do {
                while voice.inFlight < 4 {
                    let next = try await voice.reader.next()
                    guard self.voices[voice.channel] === voice, !Task.isCancelled else { return }
                    guard let next else {
                        voice.eof = true
                        if voice.inFlight == 0 { self.stop(voice.channel); voice.ended(voice.channel, nil) }
                        break
                    }
                    try self.schedule(next, voice)
                }
            } catch is CancellationError {
            } catch {
                guard self.voices[voice.channel] === voice else { return }
                self.stop(voice.channel)
                voice.ended(voice.channel, error)
            }
        }
    }

    func swapStreams(_ a: UInt64, _ b: UInt64) {
        guard a != b else { return }
        let first = voices[a], second = voices[b]
        first?.channel = b
        second?.channel = a
        voices[a] = second
        voices[b] = first
    }

    func update(_ state: PadAudioState, runtime: FirstPadRuntime) {
        if let value = state.previewGain { voices[Self.previewChannel]?.node.volume = Float(value) / 256 }
        for key in Array(voices.keys) where key != Self.movieChannel && key != Self.previewChannel &&
            key != Self.cueChannel && !state.active.contains(key) { stop(key) }
        for (channel, voice) in voices where state.active.contains(channel) {
            let gain = Float(state.categories[channel] ?? 256) / 256
            if let change = state.volumes[channel] {
                voice.volumeRamp?.cancel()
                let pause = state.musicRoom && change.target == 0 && ScriptMachine.streamSaveChannelIndex(channel) == 0
                voice.volumeRamp = ramp(voice, change, .volume, gain: gain, runtime: runtime, pauseAtEnd: pause)
            } else if voice.volumeRamp == nil, let level = state.levels[channel] {
                voice.node.volume = min(1, max(0, Float(level) * gain / 256))
            }
            if let change = state.pans[channel] {
                voice.panRamp?.cancel()
                voice.panRamp = ramp(voice, change, .pan, gain: 1, runtime: runtime)
            }
        }
    }

    func seek(_ request: ScriptMachine.SoundSeekRequest) async throws {
        let channel = request.channel
        guard let voice = voices[channel], request.milliseconds >= 0,
              voice.original.playback == .init(source: request.source, step: request.playbackStep) else {
            throw ResourceError.rejected("ipad_seek_inactive")
        }
        let prior = voice.original
        // The rightmost hit maps to the track duration. Leave a few frames
        // for the decoder so that the ordinary end callback can fire.
        let end = max(0, (prior.duration ?? 3600) - 0.005)
        let seek = min(end, Double(request.milliseconds) / 1000)
        let changed = PadSound(data: prior.data, channel: channel, repeats: prior.repeats,
                               seek: seek, gain: voice.node.volume, playback: prior.playback,
                               startPaused: voice.heldPosition != nil, duration: prior.duration)
        try await play(changed, onEnd: voice.ended)
        PadDiagnostics.event("trackSeek", ["ms": Int(request.milliseconds)])
    }

    private func ramp(_ voice: Voice, _ change: ScriptMachine.SoundControlChange, _ kind: ScriptMachine.SoundControlKind,
                      gain: Float, runtime: FirstPadRuntime, pauseAtEnd: Bool = false) -> Task<Void, Never> {
        let isVolume = kind == .volume
        let initial = isVolume ? voice.node.volume : voice.node.pan
        let target = min(1, max(isVolume ? 0 : -1, Float(change.target) * gain / 256))
        return Task { @MainActor [weak self, weak voice] in
            var elapsed = 0.0
            var last = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled, let self, let voice, self.voices[voice.channel] === voice {
                let now = ProcessInfo.processInfo.systemUptime
                if !self.suspended { elapsed += (now - last) * 1000 }
                last = now
                let s = change.sample(initial: initial, target: target, elapsedMilliseconds: elapsed)
                if isVolume { voice.node.volume = s.value } else { voice.node.pan = s.value }
                if s.completed {
                    if pauseAtEnd && voice.heldPosition == nil {
                        voice.heldPosition = voice.position
                        voice.node.pause()
                        PadDiagnostics.event("pauseTrack")
                    }
                    if isVolume { voice.volumeRamp = nil } else { voice.panRamp = nil }
                    await runtime.controlEnded(change, channel: voice.channel, kind: kind)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(15)) } catch { return }
            }
        }
    }

    func positions() -> [UInt64: Double] {
        if suspended { return pausedPositions }
        return voices.mapValues(\.position)
    }

    func suspend(_ flag: Bool) throws {
        guard suspended != flag else { return }
        pausedPositions = flag ? positions() : [:]
        suspended = flag
        if flag {
            voices.values.forEach { $0.node.pause() }
            engine.pause()
        } else if !voices.isEmpty {
            if !engine.isRunning { try engine.start() }
            for voice in voices.values where !voice.node.isPlaying && voice.heldPosition == nil { voice.node.play() }
        }
    }

    func stop(_ channel: UInt64) {
        guard let voice = voices.removeValue(forKey: channel) else { return }
        voice.task?.cancel()
        voice.volumeRamp?.cancel()
        voice.panRamp?.cancel()
        voice.node.stop()
        engine.detach(voice.node)
    }

    func stopAll() {
        for key in Array(voices.keys) { stop(key) }
        engine.stop()
        if activated {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            activated = false
        }
        suspended = false
    }
}

private final class TheoraHandle {
    let bytes: NSData
    let handle: OpaquePointer
    init(_ data: Data) throws {
        bytes = data as NSData
        guard let h = mg_video_open(bytes.bytes, bytes.length) else {
            throw ResourceError.rejected("ipad_theora_header")
        }
        handle = h
    }
    deinit { mg_video_close(handle) }
}

/// A looping scene belongs to the canvas, not to the full-screen movie
/// player. Keep one decoded frame while the script advances independently.
struct PadSceneLoop: Sendable {
    let token = UUID()
    let handle: UInt64
    let source: ScriptLocation
    let data: Data
    let poster: CGImage

    init(handle: UInt64, source: ScriptLocation, data: Data) throws {
        self.handle = handle
        self.source = source
        self.data = data
        self.poster = try PadMovie.firstSceneFrame(data)
    }
}

actor PadMovie {
    private let decoder: TheoraHandle
    nonisolated let frameRate: Double
    nonisolated let hasAudio: Bool
    private let width: Int
    private let height: Int

    init(_ data: Data) throws {
        let reader = try TheoraHandle(data)
        decoder = reader
        width = Int(mg_video_width(reader.handle))
        height = Int(mg_video_height(reader.handle))
        frameRate = mg_video_rate(reader.handle)
        if let audio = mg_audio_open(reader.bytes.bytes, reader.bytes.length) {
            mg_audio_close(audio)
            hasAudio = true
        } else {
            hasAudio = false
        }
    }

    func next() throws -> CGImage? {
        try Task.checkCancellation()
        return try Self.decode(decoder, width: width, height: height)
    }

    static func firstSceneFrame(_ data: Data) throws -> CGImage {
        let reader = try TheoraHandle(data)
        guard mg_video_width(reader.handle) == 1280, mg_video_height(reader.handle) == 720,
              mg_video_rate(reader.handle) == Double(FirstSceneVideo.frameRate),
              let first = try decode(reader, width: 1280, height: 720) else {
            throw ResourceError.rejected("ipad_scene_format")
        }
        return first
    }

    private static func decode(_ decoder: TheoraHandle, width: Int, height: Int) throws -> CGImage? {
        var pixels = Data(count: width * height * 4)
        let status = pixels.withUnsafeMutableBytes {
            mg_video_read(decoder.handle, $0.baseAddress, $0.count)
        }
        if status == 0 { return nil }
        guard status == 1, let provider = CGDataProvider(data: pixels as CFData),
              let result = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                   bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw ResourceError.rejected("ipad_theora_frame") }
        return result
    }
}

// Opt-in diagnostics contain no names, dialogue, media, paths or user progress.
enum PadDiagnostics {
    #if DEBUG
    static let enabled = ProcessInfo.processInfo.arguments.contains("--pad-smoke")
    #else
    static let enabled = false
    #endif
    static var silent: Bool { enabled }
    static func event(_ name: String, _ values: [String: Int] = [:]) {
        guard enabled else { return }
        let fields = values.keys.sorted().map { "\($0)=\(values[$0]!)" }.joined(separator: " ")
        print("pad_event=\(name) \(fields)")
    }
}
