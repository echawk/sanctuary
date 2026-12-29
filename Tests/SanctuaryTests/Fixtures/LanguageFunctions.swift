// swift-format-ignore-file
// swiftlint:disable all
import Foundation

// Functions, Closures, Key Paths and Subscripts. See docs/language.md.
func noisy() -> Int { print("noisy"); return 1 }  // expect: log

func defaultOK(_ x: Int = 1) -> Int { x }  // expect: pure
func defaultBad(_ x: Int = noisy()) -> Int { x }  // expect: log
func usesDefaultBad() -> Int { defaultBad() }  // expect: log
func variadicOK(_ xs: Int...) -> Int { xs.count }  // expect: pure
func variadicBad() -> Int { variadicOK(1, noisy()) }  // expect: log
func increment(_ x: inout Int) { x += 1 }  // expect: pure
func inoutOK(_ x: Int) -> Int { var y = x; increment(&y); return y }  // expect: pure
func noisyIncrement(_ x: inout Int) { x = noisy() }  // expect: log
func inoutBad(_ x: Int) -> Int { var y = x; noisyIncrement(&y); return y }  // expect: log
func overload(_ x: Int) -> Int { x }  // expect: pure
func overload(_ x: String) -> Int { noisy() }  // expect: log
func overloadBad() -> Int { overload("a") }  // expect: log
func nestedOK(_ x: Int) -> Int { func twice(_ y: Int) -> Int { y * 2 }; return twice(x) }  // expect: pure
func nestedBad() -> Int {  // expect: log
    func inner() -> Int { print("in"); return 1 }
    return inner()
}
func recursionOK(_ n: Int) -> Int { n <= 0 ? 0 : recursionOK(n - 1) }  // expect: pure
func recursionBad(_ n: Int) -> Int { n <= 0 ? noisy() : recursionBad(n - 1) }  // expect: log
func packOK<each T>(_ x: repeat each T) -> (repeat each T) { (repeat each x) }  // expect: pure
protocol Makes { func make() -> Int }
struct Maker: Makes { func make() -> Int { noisy() } }  // expect: log
func packBad<each T: Makes>(_ x: repeat each T) { repeat _ = (each x).make() }  // expect: log

func apply(_ f: (Int) -> Int) -> Int { f(1) }  // expect: pure
func closureOK(_ n: Int) -> Int { apply { $0 + n } }  // expect: pure
func closureBad() -> Int { apply { _ in noisy() } }  // expect: log
func closureLocalBad() -> Int { let g = { (x: Int) in noisy() }; return apply(g) }  // expect: log
func closureCalledBad() -> Int { ({ noisy() })() }  // expect: log
func returnedOK(_ n: Int) -> (Int) -> Int { { $0 + n } }  // expect: pure
func returnedBad() -> () -> Int { { noisy() } }  // expect: log
func referenceOK(_ xs: [Int]) -> [Int] { xs.map(overloadTwice) }  // expect: pure
func overloadTwice(_ x: Int) -> Int { x * 2 }  // expect: pure
func referenceBad() -> Int { let f = noisy; return f() }  // expect: log
func inArrayBad() -> Int { let fs = [noisy]; return fs[0]() }  // expect: log, unknown
func captureOK(_ xs: [Int]) -> Int { var sum = 0; xs.forEach { sum += $0 }; return sum }  // expect: pure
func captureBad() -> () -> Int { var n = 0; return { n += 1; return n } }  // expect: sharedState
func captureCopyOK() -> () -> Int { var n = 0; n += 1; return { [n] in n } }  // expect: pure
func captureNamedBad() -> () -> Void { var n = 0; let step = { n += 1 }; step(); return step }  // expect: sharedState
func captureFunctionBad() -> () -> Void {  // expect: sharedState
    var n = 0
    func step() { n += 1 }
    return step
}
func keep(_ f: @escaping () -> Void) -> () -> Void { f }  // expect: pure
func captureEscapingBad() -> () -> Void { var n = 0; return keep { n += 1 } }  // expect: sharedState
func lazyOr(_ a: Bool, _ b: @autoclosure () -> Bool) -> Bool { a || b() }  // expect: pure
func autoclosureOK(_ a: Bool) -> Bool { lazyOr(a, a) }  // expect: pure
func autoclosureBad(_ a: Bool) -> Bool { lazyOr(a, noisy() > 0) }  // expect: log
func typedClosureOK(_ f: @Sendable (Int) -> Int) -> Int { f(2) }  // expect: pure
struct Holds { var f: () -> Int }
func storedBad(_ h: Holds) -> Int { h.f() }  // expect: unknown

struct Counted { var n = 0 { didSet { print(n) } } }
func keyPathOK(_ xs: [Counted]) -> [Int] { xs.map(\.n) }  // expect: pure
func keyPathReadOK(_ c: Counted) -> Int { c[keyPath: \.n] }  // expect: pure
func keyPathWriteBad(_ c: Counted) -> Int { var d = c; d[keyPath: \.n] = 2; return d.n }  // expect: log
struct Stamped { var at: Date { Date() } }
func keyPathGetterBad(_ xs: [Stamped]) -> [Date] { xs.map(\.at) }  // expect: clock

struct Grid {
    var cells = [1, 2]
    subscript(i: Int) -> Int { get { cells[i] } set { cells[i] = newValue } }
    subscript(loud i: Int) -> Int {
        get { noisy() }  // expect: log
        set { print(newValue) }  // expect: log
    }
    subscript(with f: () -> Int) -> Int { f() }  // expect: pure
    static subscript(i: Int) -> Int { noisy() }  // expect: log
}
func subscriptOK(_ g: Grid) -> Int { var h = g; h[0] = 3; return h[0] }  // expect[index]: pure; expect[syntactic]: log
func subscriptReadBad(_ g: Grid) -> Int { g[loud: 0] }  // expect: log
func subscriptWriteBad(_ g: Grid) { var h = g; h[loud: 0] = 3 }  // expect: log
func subscriptClosureBad(_ g: Grid) -> Int { g[with: { noisy() }] }  // expect: log
func subscriptStaticBad() -> Int { Grid[0] }  // expect: log
struct Calls { func callAsFunction(_ x: Int) -> Int { noisy() } }  // expect: log
func callableBad(_ c: Calls) -> Int { c(1) }  // expect: log
struct Doubles { func callAsFunction(_ x: Int) -> Int { x * 2 } }  // expect: pure
func callableOK(_ d: Doubles) -> Int { d(1) }  // expect: pure
func calledElementBad(_ fs: [String: () -> Int]) -> Int { fs["a"]?() ?? 0 }  // expect: unknown
func calledFirstBad(_ fs: [() -> Int]) -> Int { fs.first!() }  // expect: unknown
func calledResultBad(_ f: () -> () -> Int) -> Int { f()() }  // expect: unknown
func calledChoiceBad(_ a: (() -> Int)?, _ b: @escaping () -> Int) -> Int { (a ?? b)() }  // expect: unknown
