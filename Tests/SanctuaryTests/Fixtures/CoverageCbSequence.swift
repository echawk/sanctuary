import Foundation

// `for in` over a source Sequence runs its `makeIterator()` and `next()`.

struct Countdown: Sequence, IteratorProtocol {
    var n: Int
    mutating func next() -> Int? {  // expect: clock
        _ = Date()
        if n == 0 { return nil }
        n -= 1
        return n
    }
}

struct Ticks: Sequence {
    func makeIterator() -> IndexingIterator<[Int]> {  // expect[index]: log; expect[syntactic]: clock, log
        print("tick")
        return [1, 2].makeIterator()
    }
}

func sums() -> Int {  // expect[index]: clock; expect[syntactic]: clock, log
    var t = 0
    for x in Countdown(n: 3) { t += x }
    return t
}
func ticks() -> Int {  // expect[index]: log; expect[syntactic]: clock, log
    var t = 0
    for x in Ticks() { t += x }
    return t
}
func mapsIt() -> [Int] { Countdown(n: 3).map { $0 } }  // expect: clock, log
func overArray(_ xs: [Int]) -> Int {  // expect[index]: pure; expect[syntactic]: clock, log
    var t = 0
    for x in xs { t += x }
    return t
}
