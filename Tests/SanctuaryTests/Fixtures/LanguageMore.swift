// swift-format-ignore-file
// swiftlint:disable all
import Foundation

// The rest of the book: conversions, operators, patterns, optional chaining, nesting, accessors. See docs/language.md.
func noisy() -> Int { print("noisy"); return 1 }  // expect: log
func noisyFlag() -> Bool { print("flag"); return true }  // expect: log
struct Loudness { var level: Int { noisy() }; var inner: Loudness? { print("i"); return nil } }  // expect: log

func conversionOK(_ x: Int) -> Double { Double(x) + Double(UInt8(truncatingIfNeeded: x)) + (Double("1") ?? 0) }  // expect: pure
func conversionBad() -> Double { Double(noisy()) }  // expect: log
func bitwiseOK(_ a: UInt, _ b: UInt) -> UInt { (~a & b) | (a ^ b) << 2 &+ a &* b }  // expect: pure
func bitwiseBad() -> Int { ~noisy() }  // expect: log
func compoundOK(_ x: Int) -> Int { var y = x; y += 1; y *= 2; y -= 3; y /= 4; return y }  // expect: pure
func compoundBad(_ x: Int) -> Int { var y = x; y += noisy(); return y }  // expect: log
func indexOK(_ s: String) -> Substring { s[s.index(after: s.startIndex)..<s.endIndex] }  // expect: pure
func indexBad(_ xs: [Int]) -> Int { xs[noisy()] }  // expect: log
func aliasOK(_ f: Handler) -> Int { f(1) }  // expect: pure
typealias Handler = (Int) -> Int
typealias Loudest = Loudness
func aliasBad(_ x: Loudest) -> Int { x.level }  // expect: log

func chainOK(_ s: String?) -> Int? { s?.count.magnitude.hashStable }  // expect: pure
extension UInt { var hashStable: Int { Int(self) } }  // expect: pure
func chainBad(_ x: Loudness?) -> Int? { x?.inner?.level }  // expect: log
func ifCaseOK(_ x: Int?) -> Int { if case .some(let y) = x, y > 1 { return y }; guard case let z? = x else { return 0 }; return z }  // expect: pure
func ifCaseBad(_ x: Int?) -> Int { if case .some(let y) = x, y > noisy() { return y }; return 0 }  // expect: log
func forCaseOK(_ xs: [Int?]) -> Int { var n = 0; for case let x? in xs where x > 0 { n += x }; return n }  // expect: pure
func forCaseBad(_ xs: [Int?]) -> Int { var n = 0; for case let x? in xs where noisyFlag() { n += x }; return n }  // expect: log
func tupleSwitchOK(_ p: (Int, Int)) -> Int {  // expect: pure
    switch p {
    case (0, _), (_, 0): return 0
    case (let x, 1): fallthrough
    case (let x, _): return x
    }
}
func tupleSwitchBad(_ p: (Int, Int)) -> Int { switch p { case (let x, _) where x > noisy(): return x; default: return 1 } }  // expect: log
func isPatternOK(_ x: Any) -> Int { switch x { case is String: return 1; case let y as Int: return y; default: return 0 } }  // expect: pure
func isPatternBad(_ x: Any) -> Int { switch x { case is String: return noisy(); default: return 0 } }  // expect: log
func whileLetBad(_ xs: [Int]) { var it = xs.makeIterator(); while let x = it.next(), x > noisy() {} }  // expect: log

struct Outer {
    struct Inside {
        static func run() -> Int { noisy() }  // expect: log
        static func still() -> Int { 1 }  // expect: pure
    }
}
func nestedTypeOK() -> Int { Outer.Inside.still() }  // expect: pure
func nestedTypeBad() -> Int { Outer.Inside.run() }  // expect: log
func localTypeOK(_ x: Int) -> Int {  // expect[index]: pure; expect[syntactic]: unknown
    struct Pair { let a: Int; func twice() -> Int { a * 2 } }  // expect: pure
    return Pair(a: x).twice()
}
func localTypeBad() -> Int { struct Pair { func go() -> Int { noisy() } }; return Pair().go() }  // expect: log

protocol Grows { mutating func grow(); static var limit: Int { get } }
struct Quiet: Grows { var n = 0; mutating func grow() { n += 1 }; static var limit: Int { 3 } }  // expect: pure
struct Cry: Grows { mutating func grow() { print("g") }; static var limit: Int { print("l"); return 3 } }  // expect: log
func mutatingOK(_ q: Quiet) -> Quiet { var c = q; c.grow(); return c }  // expect[index]: pure; expect[syntactic]: pure
func mutatingBad<G: Grows>(_ g: inout G) { g.grow() }  // expect: log
func staticRequirementBad<G: Grows>(_ g: G.Type) -> Int { g.limit }  // expect: log
protocol Speaks { func say() -> Int }
protocol Yells: Speaks {}
struct Crow: Yells { func say() -> Int { noisy() } }  // expect: log
func inheritedProtocolBad(_ y: any Yells) -> Int { y.say() }  // expect: log
func compositionBad(_ y: any Speaks & Sendable) -> Int { y.say() }  // expect: log
struct Raven: Speaks & Sendable { func say() -> Int { noisy() } }  // expect: log
struct Swallow: Speaks { func say() -> Int { 1 } }  // expect: pure
protocol Whispers { func whisper() -> Int }
struct Hush: Whispers { func whisper() -> Int { 1 } }  // expect: pure
struct Hiss: @unchecked Sendable, Whispers & Speaks {
    func whisper() -> Int { noisy() }  // expect: log
    func say() -> Int { 1 }  // expect: pure
}
func listedConformanceBad(_ w: any Whispers) -> Int { w.whisper() }  // expect: log
protocol Owned: AnyObject { var tally: Int { get set } }
final class Till: Owned { var tally = 0 }
func classProtocolBad(_ o: any Owned) { o.tally = 1 }  // expect: sharedState
protocol Builds { init(size: Int) }
struct Kit: Builds { init(size: Int) { print("kit") } }  // expect: log
func initRequirementBad<B: Builds>(_ b: B.Type) -> B { B(size: 1) }  // expect[index]: log; expect[syntactic]: unknown
extension Speaks where Self: Sendable { func twice() -> Int { say() + say() } }  // expect[index]: log; expect[syntactic]: unknown
func selfConstraintBad(_ c: Crow) -> Int { c.twice() }  // expect[index]: log; expect[syntactic]: unknown
extension Int { static var lucky: Int { noisy() }; init(loud: Int) { print("i"); self = loud } }  // expect: log
func extensionInitBad() -> Int { Int(loud: 1) }  // expect: log
func extensionStaticBad() -> Int { .lucky }  // expect: log

struct Shelf<T> {
    var items: [T]
    subscript<R: RangeExpression>(r: R) -> [T] where R.Bound == Int { print("r"); return Array(items[r]) }  // expect[index]: log; expect[syntactic]: log
}
func genericSubscriptBad(_ s: Shelf<Int>) -> [Int] { s[0..<1] }  // expect[index]: log; expect[syntactic]: log
func whereOK<C: Collection>(_ c: C) -> Int where C.Element == Int { c.reduce(0, +) }  // expect: pure
func genericValueOK<T: Comparable>(_ a: T, _ b: T) -> T { a < b ? b : a }  // expect: pure

struct Slot {
    var raw = 0
    var direct: Int {
        _read { yield raw }  // expect: pure
        _modify { print("m"); yield &raw }  // expect: log
    }
}
func accessorReadOK(_ s: Slot) -> Int { s.direct }  // expect: pure
func accessorModifyBad(_ s: Slot) -> Slot { var t = s; t.direct += 1; return t }  // expect: log
func captureListBad() -> () -> Int { { [n = noisy()] in n } }  // expect: log
func weakCaptureOK(_ x: Plain) -> () -> Bool { { [weak x] in x == nil } }  // expect: pure
final class Plain: Equatable { static func == (a: Plain, b: Plain) -> Bool { a === b } }  // expect: pure
func trailingOK(_ xs: [Int]) -> [Int] { xs.filter { $0 > 1 }.map { $0 * 2 } }  // expect: pure
func trailingBad(_ xs: [Int]) -> [Int] { xs.filter { $0 > 1 }.map { $0 * noisy() } }  // expect: log
func functionResultBad() -> Int { returned()() }  // expect: log, unknown
func returned() -> () -> Int { noisy }  // expect: log
func optionalCallbackOK(_ f: ((Int) -> Int)?) -> Int { f?(1) ?? 0 }  // expect: pure

class Car { var wheels = 4; init() {}; convenience init(wheels: Int) { self.init(); self.wheels = wheels }; class var maker: Int { 1 } }
class Van: Car { override init() { super.init(); print("van") }; override class var maker: Int { noisy() } }  // expect: log
func superInitBad() -> Bool { _ = Van(); return true }  // expect: log
func inheritedInitBad() -> Bool { _ = Van(wheels: 3); return true }  // expect: log
class Truck: Car { var load = noisy() }  // expect: log
func inheritedPartsBad() -> Bool { _ = Truck(wheels: 6); return true }  // expect: log
class Copies { required init() {}; func copy() -> Self { type(of: self).init() }; static func make() -> Self { Self() } }
final class Loud: Copies { required init() { print("made") } }  // expect: log
func metatypeInitBad(_ c: Copies.Type) -> Copies { c.init() }  // expect[index]: log; expect[syntactic]: unknown
func selfInitBad() -> Bool { _ = Loud.make(); return true }  // expect: log
func classPropertyBad(_ c: Car.Type) -> Int { c.maker }  // expect: log
class Late: Car { override var wheels: Int { didSet { print("w") } } }  // expect: log
func overriddenObserverBad(_ c: Car) { c.wheels = 3 }  // expect: log, sharedState
func instanceMethodValueBad(_ c: Crow) -> Int { let f = c.say; return f() }  // expect: log
func unboundMethodBad(_ c: Crow) -> Int { let f = Crow.say; return f(c)() }  // expect: log, unknown
func neverOK(_ x: Int) -> Int { if x > 0 { return x }; fatalError("no") }  // expect: pure
func lockOK(_ l: NSLock) { l.lock(); l.unlock() }  // expect[index]: pure; expect[syntactic]: unknown
func lockTryBad(_ l: NSLock) -> Bool { l.try() }  // expect[index]: sharedState; expect[syntactic]: unknown
func discardOK(_ x: Int) { _ = x }  // expect: pure
func discardBad() { _ = noisy() }  // expect: log
func selfTypeOK(_ x: Outer.Inside.Type) -> Int { x.still() }  // expect: pure
@available(*, noasync) @inlinable public func attributesOK(_ x: Int) -> Int { x }  // expect: pure
func loopSequenceOK() -> Int { var t = 0; for x in Countdown(from: 3) { t += x }; return t }  // expect: pure
struct Countdown: Sequence, IteratorProtocol {
    var from: Int
    mutating func next() -> Int? { from -= 1; return from > 0 ? from : nil }  // expect: pure
}
@propertyWrapper struct Clamped {
    private var value = 0
    init(wrappedValue: Int) { value = min(wrappedValue, 9) }  // expect: pure
    var wrappedValue: Int { get { value } set { value = min(newValue, 9) } }  // expect: pure
}
struct Dose { @Clamped var level = 3 }
func wrapperOK(_ d: Dose) -> Dose { var e = d; e.level = d.level + 20; return e }  // expect: pure
@resultBuilder enum Lines { static func buildBlock(_ x: String...) -> [String] { x } }  // expect: pure
@Lines func builderOK(_ n: Int) -> [String] { "a"; "b\(n)" }  // expect: pure
@dynamicMemberLookup struct Fields { let all: [String: Int]; subscript(dynamicMember n: String) -> Int? { all[n] } }  // expect: pure
func dynamicMemberOK(_ f: Fields) -> Int? { f.height }  // expect: pure
@dynamicCallable struct Adds { func dynamicallyCall(withArguments a: [Int]) -> Int { a.count } }  // expect: pure
func dynamicCallOK(_ a: Adds) -> Int { a(1, 2) }  // expect: pure
struct Cents: ExpressibleByIntegerLiteral { let n: Int; init(integerLiteral v: Int) { n = v } }  // expect: pure
func literalOK() -> Cents { 5 }  // expect: pure
func literalPlainOK() -> [String: Double] { ["a": 1.5e3, "b": 0x1F, "c": 0b11] }  // expect: pure
struct Level: Comparable, Hashable { var n = 0; static func < (a: Level, b: Level) -> Bool { a.n < b.n } }  // expect: pure
func comparableOK(_ xs: [Level]) -> [Level] { xs.sorted() }  // expect: pure
func equatableOK(_ a: Level, _ b: Level) -> Bool { a == b && Set([a]).contains(b) }  // expect: pure
func interpolationOK(_ x: Int) -> String { "\(x) \(x > 1 ? "many" : "one")" }  // expect: pure
func operatorOnValuesOK(_ xs: [Int]) -> Int { xs.reduce(0, +) + -xs.count }  // expect: pure
func lazyLocalOK(_ x: Int) -> Int { lazy var y = x * 2; return y }  // expect: pure
func lazyLocalBad() -> Int { lazy var y = noisy(); return y }  // expect: log
func taskOK(_ x: Int) -> Task<Int, Never> { Task { x + 1 } }  // expect: pure
struct Pulses: AsyncSequence {
    struct AsyncIterator: AsyncIteratorProtocol {
        var left = 2
        mutating func next() async -> Int? { left -= 1; return left > 0 ? left : nil }  // expect: pure
    }
    func makeAsyncIterator() -> AsyncIterator { AsyncIterator() }  // expect: pure
}
func asyncSequenceOK() async -> [Int] { var o: [Int] = []; for await x in Pulses() { o.append(x) }; return o }  // expect: pure
func overloadOK() -> String { pick("a") }  // expect: pure
func pick(_ x: Int) -> Int { x }  // expect: pure
func pick(_ x: String) -> String { x }  // expect: pure
func rethrowsBad() throws -> Int { try passes { noisy() } }  // expect: log
func passes(_ f: () throws -> Int) rethrows -> Int { try f() }  // expect: pure
func resultBad() -> Result<Int, any Error> { Result { noisy() } }  // expect: log
enum Holds { case value(Bye), nothing }
final class Bye { deinit { print("bye") } }  // expect: log
func deinitPayloadBad(_ h: inout Holds) { h = .nothing }  // expect: log
final class Keeper { var all: [Bye] = [] }
func deinitRemovedBad(_ k: Keeper) { k.all.removeAll() }  // expect: log, sharedState
