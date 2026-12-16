import Foundation

// String interpolation and `String(describing:)` run the source `description`. The argument's type is not
// known, so every source description is a possible callee.

struct Quiet: CustomStringConvertible {
    var description: String { "quiet" }  // expect: pure
}

struct Stamp: CustomDebugStringConvertible {
    var debugDescription: String {  // expect: clock
        _ = Date()
        return "stamp"
    }
}

struct Dice: CustomStringConvertible {
    var description: String { String(Int.random(in: 1...6)) }  // expect: random
}

func interpolates(_ q: Quiet) -> String { "\(q)" }  // expect: clock, random
func describing(_ q: Quiet) -> String { String(describing: q) }  // expect: clock, random
func reflecting(_ s: Stamp) -> String { String(reflecting: s) }  // expect: clock, random
func interpolatesInt(_ n: Int) -> String { "\(n)" }  // expect: clock, random
func noInterpolation(_ n: Int) -> String { String(n) }  // expect: pure
