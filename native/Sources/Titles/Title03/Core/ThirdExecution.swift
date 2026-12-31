import Darwin
import Foundation

extension ScriptMachine {
    /// One synchronous desktop dispatch batch. No await is allowed between
    /// the two thread-clock reads. A suspended process consumes no CPU.
    package mutating func runDesktopBatch(stepQuota: Int) throws -> Duration? {
        guard nativeCommandProfile == .title03, (1...10_000).contains(stepQuota) else {
            throw ResourceError.rejected("third_desktop_batch")
        }
        let start = ContinuousClock.now
        let cpuStart = try Self.threadTime()
        let initialWait = repository?.resourceProviderWait ?? .zero
        let limit = Duration.seconds(30)
        var nextCheck = limit
        var delay: Duration?
        for _ in 0..<stepQuota {
            guard phase == .ready else { break }
            if Task.isCancelled {
                stopReason = "machine_cancelled"
                phase = .stopped
                break
            }
            let provider = max(.zero, (repository?.resourceProviderWait ?? .zero) - initialWait)
            if provider >= .seconds(180) { break }
            let wall = start.duration(to: .now) - provider
            if wall >= nextCheck {
                let used = try Self.threadTime() - cpuStart
                guard used >= .zero, used < limit else {
                    stopReason = "machine_time_limit"
                    phase = .stopped
                    break
                }
                // Recheck as soon as the remaining CPU allowance could be
                // exhausted. Keep the same origin across all deschedulings.
                delay = wall - used
                nextCheck = wall + (limit - used)
            }
            // The ordinary atomic interpreter still enforces total steps,
            // call depth, resource limits, unsupported opcodes and stops.
            _ = step()
        }
        return delay
    }

    private static func threadTime() throws -> Duration {
        var value = timespec()
        guard clock_gettime(CLOCK_THREAD_CPUTIME_ID, &value) == 0 else {
            throw ResourceError.rejected("third_thread_clock")
        }
        return .seconds(value.tv_sec) + .nanoseconds(value.tv_nsec)
    }
}
