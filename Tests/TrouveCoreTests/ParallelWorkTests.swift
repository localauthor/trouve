import Foundation
import Testing
@testable import TrouveCore

@Suite struct ParallelWorkTests {
    @Test func everyItemIsTakenOnce() {
        for workers in [1, 2, 4, 9] {
            for count in [0, 1, 3, 50] {
                var taken: [Int] = []
                ParallelWork.run(count: count, workers: workers, work: { $0 * 2 },
                                 take: { result, index in
                                     #expect(result == index * 2)
                                     taken.append(index)
                                 })
                #expect(taken.sorted() == Array(0..<count))
            }
        }
    }

    @Test func cancelGenerationCallsOffEarlierTickets() {
        let cancels = CancelGeneration()
        let first = cancels.current
        #expect(!cancels.isCancelled(first))
        let second = cancels.bump()
        #expect(cancels.isCancelled(first))
        #expect(!cancels.isCancelled(second))
        #expect(cancels.current == second)
    }

    /// Stopping part way returns (no hang), starts no new item, and still takes every item
    /// that was started, so nothing is left waiting.
    @Test func stopsSoonAndReturns() {
        for workers in [1, 4] {
            let cancels = CancelGeneration()
            let ticket = cancels.current
            let started = Counter()
            var taken = 0
            ParallelWork.run(count: 1_000, workers: workers,
                             shouldStop: { cancels.isCancelled(ticket) },
                             work: { index -> Int in
                                 started.add()
                                 if index == 10 { cancels.bump() }
                                 // Later items last until the stop, however slowly it comes on
                                 // a busy Mac, so each thread can have started only one.
                                 while index > 10, !cancels.isCancelled(ticket) { Thread.sleep(forTimeInterval: 0.001) }
                                 return index
                             },
                             take: { _, _ in taken += 1 })
            #expect(taken == started.value)
            #expect(started.value < 11 + workers)   // 0 to 10, and one on each other thread
        }
    }

    /// Work that checks `shouldStop` itself (as a PDF does between pages) ends early too.
    @Test func longWorkCanStopItself() {
        let cancels = CancelGeneration()
        let ticket = cancels.current
        let stop: @Sendable () -> Bool = { cancels.isCancelled(ticket) }
        let started = Counter()
        // Called off once all four are under way.
        Thread.detachNewThread {
            while started.value < 4 { Thread.sleep(forTimeInterval: 0.005) }
            cancels.bump()
        }
        let begin = Date()
        var finished: [Bool] = []
        ParallelWork.run(count: 4, workers: 4, shouldStop: stop,
                         work: { _ -> Bool in
                             started.add()
                             for _ in 0..<1_000 {   // 10 s if never stopped
                                 if stop() { return false }
                                 Thread.sleep(forTimeInterval: 0.01)
                             }
                             return true
                         },
                         take: { done, _ in finished.append(done) })
        #expect(Date().timeIntervalSince(begin) < 8)   // a busy Mac can take a few seconds to start it
        #expect(finished == [false, false, false, false])
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func add() { lock.lock(); count += 1; lock.unlock() }
}
