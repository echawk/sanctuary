import Foundation

// String interpolation and `String(describing:)` run the source `description`. By the text-conversion convention
// (`TextConversions.swift`) they are pure, and a conformance is checked against that bound: the effect of a
// `description` is reported at the conformance, not at the code that formats the value.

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

func interpolates(_ q: Quiet) -> String { "\(q)" }  // expect: pure
func describing(_ q: Quiet) -> String { String(describing: q) }  // expect: pure
func reflecting(_ s: Stamp) -> String { String(reflecting: s) }  // expect: pure
func interpolatesInt(_ n: Int) -> String { "\(n)" }  // expect: pure
func noInterpolation(_ n: Int) -> String { String(n) }  // expect: pure
