#if TITLE05_DESKTOP || TITLE01_DESKTOP || TITLE02_DESKTOP || TITLE03_DESKTOP
import Foundation

/// Keep the script VM and the synchronous Core Graphics compositor on a
/// dedicated macOS thread. Drawing nested menu surfaces during timed waits
/// can exceed a Swift cooperative worker's stack, even in optimized builds.
/// A process has one such worker. It sleeps until a player job is enqueued.
final class FifthPlayerExecutor: SerialExecutor, @unchecked Sendable {
    static let shared = FifthPlayerExecutor()
    private let ready = NSCondition()
    // All queue reads and writes are inside ready's critical section.
    private var jobs: [UnownedJob] = []

    private init() {
        let worker = Thread { [self] in
            #if TITLE05_CHECKS
            FileHandle.standardError.write(Data("audit_worker_stack=\(pthread_get_stacksize_np(pthread_self()))\n".utf8))
            #endif
            let executor = asUnownedSerialExecutor()
            while true {
                let job = take()
                autoreleasepool { job.runSynchronously(on: executor) }
            }
        }
        worker.stackSize = 8 * 1024 * 1024
        worker.name = "Mangekyou Player"
        worker.qualityOfService = .userInitiated
        worker.start()
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let task = UnownedJob(job)
        ready.lock()
        jobs.append(task)
        ready.signal()
        ready.unlock()
    }

    private func take() -> UnownedJob {
        ready.lock()
        defer { ready.unlock() }
        while jobs.isEmpty { ready.wait() }
        return jobs.removeFirst()
    }
}
#endif
