import Foundation

// Framework code that compares through a source `<`: `sorted()`, `min()`, `>`, ranges. The receiver's element type
// is not known to either mode, so every source `<` of a Comparable type is a possible callee.

struct ByClock: Comparable {
    var n: Int
    static func < (a: ByClock, b: ByClock) -> Bool {  // expect: clock
        _ = Date()
        return a.n < b.n
    }
}

func sortsByClock(_ xs: [ByClock]) -> [ByClock] { xs.sorted() }  // expect: clock
func sortsInPlace(_ xs: inout [ByClock]) { xs.sort() }  // expect: clock
func minOf(_ xs: [ByClock]) -> ByClock? { xs.min() }  // expect: clock
func maxOf(_ xs: [ByClock]) -> ByClock? { xs.max() }  // expect: clock
func greater(_ a: ByClock, _ b: ByClock) -> Bool { a > b }  // expect: clock
func lessOrEqual(_ a: ByClock, _ b: ByClock) -> Bool { a <= b }  // expect: clock
func rangeOf(_ a: ByClock, _ b: ByClock) -> ClosedRange<ByClock> { a...b }  // expect: clock
func lessDirect(_ a: ByClock, _ b: ByClock) -> Bool { a < b }  // expect: clock
// Imprecise by design: `<` on Int is matched by name to every source `<`.
func sortsByKey(_ xs: [ByClock]) -> [ByClock] { xs.sorted { $0.n < $1.n } }  // expect: clock
func sortsByOperator(_ xs: [Int]) -> [Int] { xs.sorted(by: <) }  // expect: clock
