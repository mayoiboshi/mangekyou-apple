/// Candidate for the signed 32-bit comparison at 0x59fada–0x59fae0.
/// The caller supplies the native-style millisecond clock and configured lock
/// interval; script ticks and host decoding time are not substitutes.
enum DirectSoundTiming {
    static func permitsPlayback(now: UInt32, previous: UInt32?, lockMilliseconds: Int32) -> Bool {
        // An unused channel has no prior playback clock. Zero remains a valid
        // timestamp for a channel that actually started at the wrap boundary.
        guard let previous else { return true }
        return Int32(bitPattern: now &- previous) >= lockMilliseconds
    }
}
