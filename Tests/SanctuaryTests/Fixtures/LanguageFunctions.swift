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
func storedLoudBad(_ c: Clocked) -> Int { c.loud() }  // expect[index]: log; expect[syntactic]: unknown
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
func calledElementOK(_ fs: [String: () -> Int]) -> Int { fs["a"]?() ?? 0 }  // expect[index]: pure; expect[syntactic]: unknown
func calledFirstBad(_ fs: [() -> Int]) -> Int { fs.first!() }  // expect: unknown
func calledResultBad(_ f: () -> () -> Int) -> Int { f()() }  // expect: unknown
func calledChoiceOK(_ a: (() -> Int)?, _ b: @escaping () -> Int) -> Int { (a ?? b)() }  // expect[index]: pure; expect[syntactic]: unknown

// Functions that are kept somewhere and taken out again (design decision 28).
struct Clocked { let quiet: () -> Int; var loud: () -> Int }
func makesClocked() -> Clocked { Clocked(quiet: { 1 }, loud: { noisy() }) }  // expect: log
func passStoredOK(_ c: Clocked) -> Int { typedClosureOK2(c.quiet) }  // expect[index]: pure; expect[syntactic]: unknown
func passStoredBad(_ c: Clocked) -> Int { typedClosureOK2(c.loud) }  // expect[index]: log; expect[syntactic]: unknown
func typedClosureOK2(_ f: () -> Int) -> Int { f() }  // expect: pure
func bindStoredBad(_ c: Clocked) -> Int { let f = c.loud; return typedClosureOK2(f) }  // expect[index]: log; expect[syntactic]: unknown
func mapStoredBad(_ c: Clocked) -> [Int] { [1].map { _ in 1 } + [c.loud].map { $0() } }  // expect[index]: log; expect[syntactic]: unknown
func copyStoredOK(_ c: Clocked) -> Clocked { Clocked(quiet: c.quiet, loud: c.quiet) }  // expect: pure
final class Slot {
    private var quiet: (() -> Int)?
    private var loud: (() -> Int)?
    private var opaque: (() -> Int)?
    func setQuiet(_ f: @escaping () -> Int) { quiet = f }  // expect: sharedState
    func setLoud(_ f: @escaping () -> Int) { self.loud = f }  // expect: sharedState
    func setOpaque(_ f: @escaping () -> () -> Int) { opaque = f() }  // expect: sharedState
    func isSetBad() -> Bool { quiet != nil && opaque != nil }  // expect: sharedState
    func runQuiet() -> Int { if let quiet { return quiet() }; return 0 }  // expect[index]: sharedState; expect[syntactic]: unknown
    func runLoud() -> Int { guard let f = loud else { return 0 }; return f() }  // expect[index]: log, sharedState; expect[syntactic]: sharedState, unknown
    func runOpaque() -> Int { opaque?() ?? 0 }  // expect: sharedState, unknown
}
func slotLoudBad(_ s: Slot) -> Int { s.runLoud() }  // expect[index]: log, sharedState; expect[syntactic]: sharedState, unknown
func slotQuietBad(_ s: Slot) -> Int { s.runQuiet() }  // expect[index]: sharedState; expect[syntactic]: unknown
func slotOpaqueBad(_ s: Slot) -> Int { s.runOpaque() }  // expect: sharedState, unknown
func setsSlots(_ s: Slot) { s.setQuiet { 1 }; s.setLoud { noisy() } }  // expect: log, sharedState
struct Listeners {
    private var all: [() -> Int] = []
    private var named: [String: () -> Int] = [:]
    private var hidden: [() -> Int] = []
    mutating func add(_ f: @escaping () -> Int) { all.append(f) }  // expect: pure
    mutating func add(_ f: @escaping () -> Int, as name: String) { named[name] = f }  // expect: pure
    mutating func merge(_ more: [() -> Int]) { hidden += more }  // expect[index]: unknown; expect[syntactic]: unknown
    func countOK() -> Int { all.count + named.count }  // expect: pure
    func runAllBad() { all.forEach { _ = $0() } }  // expect[index]: log; expect[syntactic]: unknown
    func loopAllBad() { for f in all { _ = f() } }  // expect[index]: log; expect[syntactic]: unknown
    func runNamedOK(_ name: String) -> Int { named[name]?() ?? 0 }  // expect[index]: pure; expect[syntactic]: unknown
    func runHiddenBad() { for f in hidden { _ = f() } }  // expect: unknown
}
func addsListeners() { var l = Listeners(); l.add { noisy() }; l.add({ 2 }, as: "b") }  // expect: log
enum Step { case run(() -> Int), wait(Int, then: () -> Int), stop, idle(() -> Int) }
func makesSteps() -> [Step] { [.run { 1 }, Step.wait(2, then: { noisy() }), .stop] }  // expect: log
func payloadOK(_ s: Step) -> Int { if case .run(let f) = s { return f() }; return 0 }  // expect[index]: pure; expect[syntactic]: unknown
func payloadBad(_ s: Step) -> Int {  // expect[index]: log; expect[syntactic]: unknown
    switch s {
    case .wait(let n, let f): return n + typedClosureOK2(f)
    default: return 0
    }
}
func payloadUnseenBad(_ s: Step) -> Int { guard case let .idle(f) = s else { return 0 }; return f() }  // expect: unknown
enum Priced { case item(Int = noisy()), free }  // expect: log
func payloadDefaultBad() -> Priced { .item() }  // expect: log
func payloadNoDefaultOK() -> Priced { .free }  // expect: pure
