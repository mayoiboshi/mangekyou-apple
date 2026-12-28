/// A least-recently-used playback cache bounded by entry count and caller-supplied byte cost.
public struct PlaybackCache<Key: Hashable, Value> {
    private struct Entry {
        let value: Value
        let cost: Int
        var lastUse: UInt64
    }

    private let byteLimit: Int
    private let entryLimit: Int
    private var entries: [Key: Entry] = [:]
    private var bytes = 0
    private var clock: UInt64 = 0

    public init(byteLimit: Int, entryLimit: Int) {
        self.byteLimit = byteLimit
        self.entryLimit = entryLimit
    }

    public mutating func value(for key: Key) -> Value? {
        guard var entry = entries[key] else { return nil }
        entry.lastUse = nextUse()
        entries[key] = entry
        return entry.value
    }

    public mutating func insert(_ value: Value, for key: Key, cost: Int) {
        guard byteLimit > 0, entryLimit > 0, cost >= 0, cost <= byteLimit else { return }
        removeValue(for: key)
        while cost > byteLimit - bytes || entries.count >= entryLimit {
            guard let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse }) else { break }
            removeValue(for: oldest.key)
        }
        let lastUse = nextUse()
        entries[key] = Entry(value: value, cost: cost, lastUse: lastUse)
        bytes += cost
    }

    public mutating func removeValue(for key: Key) {
        if let entry = entries.removeValue(forKey: key) {
            bytes -= entry.cost
        }
    }

    private mutating func nextUse() -> UInt64 {
        if clock == .max {
            let oldestFirst = entries.sorted { $0.value.lastUse < $1.value.lastUse }
            for (index, entry) in oldestFirst.enumerated() {
                entries[entry.key]?.lastUse = UInt64(index)
            }
            clock = UInt64(oldestFirst.count)
        }
        clock += 1
        return clock
    }
}
