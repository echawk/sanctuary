import Foundation

// `#if`: the compiler builds one branch, so the index describes one. Functions and statements in the others
// are read syntactically, and a call that resolves to one branch also reaches its twin.

#if canImport(Darwin)
    func platformNow() -> Int { 0 }  // expect: pure
    func darwinOnly() -> Int { 1 }  // expect: pure
#else
    func platformNow() -> Int { Int(Date().timeIntervalSince1970) }  // expect: clock
    func otherOnly() -> Int { Int(Date().timeIntervalSince1970) }  // expect: clock
#endif

func callsPlatform() -> Int { platformNow() }  // expect: clock
func inline() -> Int {  // expect: clock
    #if canImport(Darwin)
        return 0
    #else
        return Int(Date().timeIntervalSince1970)
    #endif
}
func inlineElseIf() -> Int {  // expect: log
    #if os(Linux)
        print("linux")
    #elseif os(Windows)
        print("windows")
    #endif
    return 0
}
func activeBranch() -> Int {  // expect: pure
    #if canImport(Darwin)
        return 1
    #else
        return 2
    #endif
}

struct Probe {
    #if canImport(Darwin)
        var level: Int { 1 }  // expect: pure
    #else
        var level: Int { Int(Date().timeIntervalSince1970) }  // expect: clock
    #endif
}

func readsProbe(_ p: Probe) -> Int { p.level }  // expect: clock

func fileInfo(  // expect: pure
    _ file: String = #file, _ line: Int = #line, _ fn: String = #function
) -> String {
    "\(file) \(line) \(fn)"
}
