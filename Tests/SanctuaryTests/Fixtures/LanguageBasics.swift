// swift-format-ignore-file
// swiftlint:disable all
import Foundation

// The Basics, Basic Operators, Strings, Collection Types and Control Flow. See docs/language.md.
func noisy() -> Int { print("noisy"); return 1 }  // expect: log
func noisyFlag() -> Bool { print("flag"); return true }  // expect: log

func constantsOK(_ x: Int) -> Int { let y = x; var z = y; z += 1; return z }  // expect: pure
func constantsBad() -> Int { let y = noisy(); return y }  // expect: log
func tupleOK(_ p: (low: Int, high: Int)) -> Int { let (a, b) = p; return a + b + p.low }  // expect: pure
func tupleBad() -> (Int, Int) { (1, noisy()) }  // expect: log
func optionalOK(_ x: Int?) -> Int { if let x { return x }; guard let y = x else { return 0 }; return y }  // expect: pure
func optionalBad(_ x: Int?) -> Int { x ?? noisy() }  // expect: log
func assertsOK(_ x: Int) -> Int { precondition(x > 0); assert(x > 1, "small"); return x }  // expect: pure
func assertsBad() -> Int { precondition(noisyFlag()); return 1 }  // expect: log
func castOK(_ x: Any) -> Int { (x as? Int) ?? (x is String ? 1 : 0) }  // expect: pure
func castBad() -> Any { noisy() as Any }  // expect: log

func arithmeticOK(_ a: Int, _ b: Int) -> Int { (a + b) * 2 - a % 3 &+ b }  // expect: pure
func shortCircuitBad(_ a: Bool) -> Bool { a && noisyFlag() }  // expect: log
func ternaryOK(_ a: Bool) -> Int { a ? 1 : 2 }  // expect: pure
func ternaryBad(_ a: Bool) -> Int { a ? noisy() : 2 }  // expect: log
func rangeOK(_ n: Int) -> Bool { (0..<n).contains(3) && (1...).contains(n) }  // expect: pure
func rangeBad() -> Range<Int> { 0..<noisy() }  // expect: log
func identityOK(_ a: Plain, _ b: Plain) -> Bool { a === b }  // expect: pure
func identityBad(_ a: Plain) -> Int { ObjectIdentifier(a).hashValue }  // expect: nondeterministic
final class Plain {}

func stringOK(_ s: String) -> String { s.uppercased() + String(s.prefix(2)) + "\(s.count)" }  // expect: pure
func stringBad() -> String { "\(noisy())" }  // expect: log
func localeBad(_ s: String) -> String { s.localizedUppercase }  // expect: env
func multilineOK(_ n: Int) -> String {  // expect: pure
    """
    value \(n)
    """
}
func regexOK(_ s: String) -> Bool { s.contains(#/[a-z]+(?<tail>\d)/#) }  // expect: pure

func arrayOK(_ xs: [Int]) -> [Int] { var a = xs; a.append(1); a[0] = 2; return a + [3] }  // expect: pure
func arrayBad() -> [Int] { [1, noisy()] }  // expect: log
func setOK(_ s: Set<Int>) -> [Int] { s.contains(1) ? s.sorted() : s.map { $0 + 1 }.sorted() }  // expect: pure
func setOrderBad(_ s: Set<Int>) -> [Int] { s.map { $0 + 1 } }  // expect: nondeterministic
func setLoopOK(_ s: Set<Int>) -> Int { var n = 0; for _ in s { n += 1 }; return n }  // expect: pure
func setLoopBad(_ s: Set<Int>) -> [Int] { var o: [Int] = []; for x in s { o.append(x) }; return o }  // expect: nondeterministic
func dictionaryOK(_ d: [String: Int]) -> [String: Int] {  // expect: pure
    var out: [String: Int] = [:]
    for (key, value) in d where value > 0 { out[key] = value + 1 }
    return out
}
func dictionaryBad(_ d: [String: Int]) -> String? { d.keys.first }  // expect: nondeterministic
func sortedOK(_ d: [String: Int]) -> [String] {  // expect: pure
    d.sorted { ($0.value, $0.key) < ($1.value, $1.key) }.map(\.key)
}
func sortedTiesBad(_ d: [String: Int]) -> [String] { d.sorted { $0.value < $1.value }.map(\.key) }  // expect: nondeterministic
func sortedChainOK(_ s: Set<Int>) -> [Int] {  // expect: pure
    let byDigit = s.sorted { $0 % 10 != $1 % 10 ? $0 % 10 < $1 % 10 : $0 < $1 }
    return byDigit.first == nil ? [] : s.sorted { a, b in
        if a % 10 != b % 10 { return a % 10 < b % 10 }
        return a < b
    }
}
func loopSumOK(_ d: [String: Int]) -> Int { var n = 0; for (_, v) in d { n += v * 2 }; return n }  // expect: pure
func loopSumBad(_ d: [String: Double]) -> Double { var n = 0.0; for (_, v) in d { n += v }; return n }  // expect: nondeterministic
func tallyOK(_ s: Set<String>) -> [Int: Int] {  // expect: pure
    var out: [Int: Int] = [:]
    for word in s { out[word.count, default: 0] += word.count }
    return out
}
func largestTieBad(_ d: [String: Int]) -> String? { d.max { $0.value < $1.value }?.key }  // expect: nondeterministic
func sumOK(_ d: [String: Int]) -> Int { d.values.reduce(0, +) }  // expect: pure
func sumBad(_ d: [String: Double]) -> Double { d.values.reduce(0, +) }  // expect: nondeterministic
func statefulBad(_ s: Set<Int>) -> Set<Int> {  // expect: nondeterministic
    var left = 2
    return s.filter { _ in left -= 1; return left > 0 }
}
func hashBad(_ s: String) -> Int { s.hashValue }  // expect: nondeterministic
func hasherBad(_ s: String) -> Int { var h = Hasher(); h.combine(s); return h.finalize() }  // expect[index]: nondeterministic; expect[syntactic]: nondeterministic, unknown

func ifOK(_ x: Int) -> Int { if x > 1 { return 1 } else if x > 0 { return 2 }; return 3 }  // expect: pure
func ifBad() -> Int { if noisyFlag() { return 1 }; return 2 }  // expect: log
func ifValueOK(_ x: Int) -> Int { let y = if x > 0 { 1 } else { 2 }; return y }  // expect: pure
func ifValueBad(_ x: Int) -> Int { let y = if x > 0 { noisy() } else { 2 }; return y }  // expect: log
func guardBad() -> Int { guard noisyFlag() else { return 1 }; return 2 }  // expect: log
func switchOK(_ x: Int) -> Int {  // expect: pure
    switch x {
    case 0: return 1
    case 1...3 where x != 2: return 2
    case let y: return y
    }
}
func switchBad(_ x: Int) -> Int { switch x { case let y where noisyFlag(): return y; default: return 0 } }  // expect: log
struct Loud { static func ~= (a: Loud, b: Int) -> Bool { print("match"); return true } }  // expect: log
func patternBad(_ x: Int) -> Int { switch x { case Loud(): return 1; default: return 0 } }  // expect: log
func whileOK(_ n: Int) -> Int { var i = 0; while i < n { i += 1 }; repeat { i -= 1 } while i > 0; return i }  // expect: pure
func whileBad() { while noisyFlag() { break } }  // expect: log
func repeatBad() { repeat {} while noisyFlag() }  // expect: log
func labeledOK(_ n: Int) -> Int { outer: for i in 0..<n { for _ in 0..<i { continue outer } }; return n }  // expect: pure
func labeledBad() { outer: for _ in 0..<3 { if noisyFlag() { break outer } } }  // expect: log
func deferOK(_ x: Int) -> Int { var y = x; defer { y = 0 }; return y }  // expect: pure
func deferBad() -> Int { defer { print("late") }; return 1 }  // expect: log
func availableOK() -> Int { if #available(macOS 14, *) { return 1 }; return 2 }  // expect: pure
func doOK(_ x: Int) -> Int { do { let y = x; return y } }  // expect: pure
func doBad() -> Int { do { return noisy() } }  // expect: log
