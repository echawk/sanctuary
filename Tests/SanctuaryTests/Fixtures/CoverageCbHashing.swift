import Foundation

// Set and Dictionary hash and compare their elements through the source `hash(into:)` and `==`.

struct ByHash: Hashable {
    var n: Int
    func hash(into hasher: inout Hasher) {  // expect: clock
        _ = Date()
        hasher.combine(n)
    }
    static func == (a: ByHash, b: ByHash) -> Bool { a.n == b.n }  // expect: pure
}

func inserts(_ s: inout Set<ByHash>, _ x: ByHash) { s.insert(x) }  // expect: clock
func looksUp(_ d: [ByHash: Int], _ k: ByHash) -> Int? { d[k] }  // expect: clock
func contains(_ s: Set<ByHash>, _ x: ByHash) -> Bool { s.contains(x) }  // expect: clock
func dictLiteral(_ k: ByHash) -> [ByHash: Int] { [k: 1] }  // expect: clock
func makesSet(_ xs: [ByHash]) -> Set<ByHash> { Set(xs) }  // expect: clock
func groups(_ xs: [ByHash]) -> [ByHash: [ByHash]] { Dictionary(grouping: xs) { $0 } }  // expect: clock
func unrelated(_ n: Int) -> Int { n + 1 }  // expect: pure
