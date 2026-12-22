import Foundation

/// A counter that says whether a job has been called off. A job notes `current` when it is
/// asked for; `bump()` calls off every job asked for before it. Safe to use from any thread.
public final class CancelGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0   // guarded by `lock`

    public init() {}

    public var current: Int {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    /// Calls off every job that noted an earlier `current`; returns the new value.
    @discardableResult
    public func bump() -> Int {
        lock.lock(); defer { lock.unlock() }
        value += 1
        return value
    }

    /// Whether a job that noted `ticket` has been called off since.
    public func isCancelled(_ ticket: Int) -> Bool { current != ticket }
}

/// Runs a piece of work for many items on a few threads at once.
public enum ParallelWork {
    private enum Event<Result> { case done(Result, Int), exited }

    /// Calls `work` for each index in `0..<count`, on up to `workers` threads at a time, and
    /// `take` on the calling thread for each result as it comes in (in no particular order),
    /// so whatever `take` does happens one at a time.
    ///
    /// Once `shouldStop` returns true, no new item is started: the items being worked on are
    /// let finish (and still passed to `take`, which can check `shouldStop` itself), and this
    /// returns once every thread has finished. `work` can check `shouldStop` to finish early.
    public static func run<Result>(count: Int, workers: Int, qos: DispatchQoS.QoSClass = .utility,
                                   shouldStop: @escaping @Sendable () -> Bool = { false },
                                   work: @escaping (Int) -> Result,
                                   take: (Result, Int) -> Void) {
        guard count > 0 else { return }
        let threads = max(1, min(workers, count))
        let lock = NSLock()
        var next = 0                       // guarded by `lock`
        var events: [Event<Result>] = []   // guarded by `lock`
        // One signal for each event: every file done, and every thread that ends.
        let ready = DispatchSemaphore(value: 0)
        for _ in 0..<threads {
            DispatchQueue.global(qos: qos).async {
                while !shouldStop() {
                    lock.lock(); let index = next; next += 1; lock.unlock()
                    guard index < count else { break }
                    let result = work(index)
                    lock.lock(); events.append(.done(result, index)); lock.unlock()
                    ready.signal()
                }
                lock.lock(); events.append(.exited); lock.unlock()
                ready.signal()
            }
        }
        // Each wait uses up one signal, and there's one signal per event, so a wait can only
        // block while some event is still to come: this can't hang. A thread's results are
        // listed before it ends, so they're all taken by the time the last thread has ended.
        var exited = 0
        while exited < threads {
            ready.wait()
            lock.lock(); let batch = events; events.removeAll(); lock.unlock()
            for event in batch {
                switch event {
                case let .done(result, index): take(result, index)
                case .exited: exited += 1
                }
            }
        }
    }
}
