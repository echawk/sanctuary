import Foundation

// A source AsyncSequence: `for await` runs its makeAsyncIterator() and next(), which the syntax hides.
struct Ticker: AsyncSequence, AsyncIteratorProtocol {
    typealias Element = Date
    mutating func next() async -> Date? { Date() }
    func makeAsyncIterator() -> Ticker { self }
}

func makeInts() -> AsyncStream<Int> { AsyncStream { $0.finish() } }

@Effects(.clock) func forAwaitTicker() async {
    for await t in Ticker() {
        _ = t
        break
    }
}
@Effects(.clock) func forAwaitTickerInGroup() async {
    await withTaskGroup(of: Void.self) { group in
        group.addTask {
            for await t in Ticker() {
                _ = t
                break
            }
        }
    }
}
// Over a standard-library sequence the loop is pure, once the index shows the iterator is not ours.
func forAwaitStdlib() async -> Int {
    var sum = 0
    for await n in makeInts() { sum += n }
    return sum
}
