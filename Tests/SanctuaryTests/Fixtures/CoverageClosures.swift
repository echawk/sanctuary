import Foundation

// Closure values: a call of a function-typed parameter adds nothing; the closure passed in is charged where it is
// written. A stored closure, or one of unknown origin, is an unknown callee (`.unknown`).

func stamp() -> Int { Int(Date().timeIntervalSince1970) }  // expect: clock
func one() -> Int { 1 }  // expect: pure

func applyTwice(_ body: () -> Int) -> Int { body() + body() }  // expect: pure
func mapAll<T, U>(_ xs: [T], _ f: (T) -> U) -> [U] {  // expect: pure
    var out: [U] = []
    for x in xs { out.append(f(x)) }
    return out
}
func forwards(_ body: () -> Int) -> Int { applyTwice(body) }  // expect: pure
func forwardsInClosure(_ body: () -> Int) -> Int { applyTwice { body() } }  // expect: pure
func forwardsDeep(_ body: () -> Int) -> Int { forwards(body) }  // expect: pure
func throwsThrough<T>(_ body: () throws -> T) rethrows -> T { try body() }  // expect: pure
func asyncParam(_ body: () async -> Int) async -> Int { await body() }  // expect: pure
func optionalParam(_ body: (() -> Int)?) -> Int { body?() ?? 0 }  // expect: pure
func sendableParam(_ body: @Sendable () -> Int) -> Int { body() }  // expect: pure

typealias Opr = (Int) -> Int
func aliasParam(_ op: Opr) -> Int { op(1) }  // expect: pure

func usesPure() -> Int { applyTwice { 1 } }  // expect: pure
func usesClock() -> Int { applyTwice { Int(Date().timeIntervalSince1970) } }  // expect: clock
func usesClockViaForward() -> Int { forwards { Int(Date().timeIntervalSince1970) } }  // expect: clock
func usesClockDeep() -> Int { forwardsDeep { stamp() } }  // expect: clock
func mapsPure() -> [Int] { mapAll([1, 2]) { $0 + 1 } }  // expect: pure
func mapsEffectful() -> [Int] { mapAll([1, 2]) { $0 + stamp() } }  // expect: clock
func passesPureRef() -> Int { applyTwice(one) }  // expect: pure
func passesClockRef() -> Int { applyTwice(stamp) }  // expect: clock
func passesInitRef() -> [Date] { mapAll([1.0], Date.init(timeIntervalSince1970:)) }  // expect: pure
func passesNowInitRef() -> Int {  // expect: clock
    throwsThrough(Date.init).timeIntervalSince1970 > 0 ? 1 : 0
}
func asyncUse() async -> Int { await asyncParam { stamp() } }  // expect: clock
func asyncPureUse() async -> Int { await asyncParam { 1 } }  // expect: pure

final class Store {
    var handler: () -> Int = { 0 }  // expect: pure
    let validator: (Int) -> Bool
    init(validator: @escaping (Int) -> Bool) { self.validator = validator }  // expect: pure
    func run() -> Int { handler() }  // expect[index]: sharedState; expect[syntactic]: sharedState, unknown
    func check(_ n: Int) -> Bool { validator(n) }  // expect[index]: pure; expect[syntactic]: unknown
}
func escapes(_ body: @escaping () -> Int) -> Store {  // expect: pure
    let s = Store { _ in true }
    s.handler = body
    return s
}
func callsStored(_ s: Store) -> Int { s.handler() }  // expect[index]: sharedState; expect[syntactic]: sharedState, unknown
func unknownOrigin(_ s: Store) -> Int {  // expect[index]: sharedState; expect[syntactic]: sharedState, unknown
    let f = s.handler
    return f()
}
func notAFunctionType<T>(_ value: T, _ call: Opr) -> Int { call(2) }  // expect: pure

func localClosure() -> Int {  // expect: clock
    let f = { Int(Date().timeIntervalSince1970) }
    return f()
}
func localPureClosure() -> Int {  // expect: pure
    let f = { 1 }
    return f()
}
func localRef() -> Int {  // expect: clock
    let f = stamp
    return f()
}
func localInitRef() -> Date {  // expect: clock
    let f = Date.init(timeIntervalSinceNow:)
    return f(0)
}
func localFunction() -> Int {  // expect: pure
    func helper(_ n: Int) -> Int { n + 1 }
    return helper(1)
}
func nestedForwardingInLocalFunction(_ body: () -> Int) -> Int {  // expect: pure
    func inner() -> Int { body() }
    return inner()
}
func closureWithTypedParameter() -> Int {  // expect: pure
    let run = { (f: () -> Int) in f() }
    return run { 3 }
}
