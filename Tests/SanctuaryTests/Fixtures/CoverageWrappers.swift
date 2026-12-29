import Foundation
import Observation

// Property wrappers, `@Observable` and `@TaskLocal`: reading or writing a wrapped property runs the wrapper's
// accessors, and constructing the owner runs its initialiser.

@propertyWrapper
struct Stamped {
    private var stored: Int
    init(wrappedValue: Int) { stored = wrappedValue }  // expect: pure
    var wrappedValue: Int {
        get { stored + Int(Date().timeIntervalSince1970) }  // expect: clock
        set { stored = newValue }  // expect: pure
    }
    var projectedValue: Int { stored }  // expect: pure
}

@propertyWrapper
struct Logged {
    private var value: Int
    init(wrappedValue: Int) {  // expect: log
        value = wrappedValue
        print("init")
    }
    var wrappedValue: Int {
        get { value }  // expect: pure
        set { value = newValue }  // expect: pure
    }
}

struct Holder {
    @Stamped var level = 1
    func readLevel() -> Int { level }  // expect: clock
    mutating func writeLevel() { level = 3 }  // expect: pure
    func readProjected() -> Int { $level }  // expect: pure
    func viaSelf() -> Int { self.level }  // expect: clock
}

struct LogHolder { @Logged var count = 0 }

func makesLogHolder() -> LogHolder { LogHolder() }  // expect: log
func readsFromOutside(_ h: Holder) -> Int { h.level }  // expect: clock
func writesFromOutside(_ h: inout Holder) { h.level = 2 }  // expect: pure

@Observable final class Model {
    var count = 0
    var label = "x"
    func bump() { count += 1 }  // expect: sharedState
    var doubled: Int { count * 2 }  // expect: sharedState
    func stampIt() { count = Int(Date().timeIntervalSince1970) }  // expect: clock, sharedState
}

func readsModel(_ m: Model) -> Int { m.count }  // expect: sharedState
func writesModel(_ m: Model) { m.count = 5 }  // expect: sharedState
func readsDerived(_ m: Model) -> Int { m.doubled }  // expect: sharedState

enum Ctx {
    @TaskLocal static var level: Int = 0
}

func readsTaskLocal() -> Int { Ctx.level }  // expect: sharedState
func scopesTaskLocal() -> Int { Ctx.$level.withValue(2) { Ctx.level } }  // expect: sharedState
func scopesWithClock() -> Int {  // expect: clock
    Ctx.$level.withValue(2) { Int(Date().timeIntervalSince1970) }
}
