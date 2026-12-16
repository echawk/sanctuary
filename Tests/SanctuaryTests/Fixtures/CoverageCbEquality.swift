import Foundation

// `contains(_:)`, `==` on collections and `!=` run the source `==`.

struct ByEq: Equatable {
    var n: Int
    static func == (a: ByEq, b: ByEq) -> Bool {  // expect: clock
        _ = Date()
        return a.n == b.n
    }
}

func arrayContains(_ xs: [ByEq], _ x: ByEq) -> Bool { xs.contains(x) }  // expect: clock
func equalsOp(_ a: ByEq, _ b: ByEq) -> Bool { a == b }  // expect: clock
func notEquals(_ a: ByEq, _ b: ByEq) -> Bool { a != b }  // expect: clock
func arraysEqual(_ a: [ByEq], _ b: [ByEq]) -> Bool { a == b }  // expect: clock
func indexOf(_ xs: [ByEq], _ x: ByEq) -> Int? { xs.firstIndex(of: x) }  // expect: clock
func unrelated(_ n: Int) -> Int { n + 1 }  // expect: pure
