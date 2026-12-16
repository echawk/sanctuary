import CFixture
import Foundation

// Functions of a dependency package. The sanctuary attributes are blanked before compiling (see the test
// harness), so a function can carry one without the package depending on the Sanctuary library.

public func plainValue(_ x: Int) -> Int { x * 2 }

public func readsClock() -> Date { Date() }

public func logsLine(_ text: String) { print(text) }

public func viaMiddle() -> Date { readsClock() }

public func rollsDice() -> Int { Int.random(in: 1...6) }

public func readsEnvironment() -> String? { ProcessInfo.processInfo.environment["HOME"] }

/// An annotated dependency function: callers see exactly `.db`, whatever the body does.
@Effects(.db)
public func fetchRow() -> Date { Date() }

/// An annotated pure function.
@Pure
public func declaredPure(_ x: Int) -> Int {
    // MUTATE annotated
    return x + 1
}

public func cSum(_ a: Int32, _ b: Int32) -> Int32 { fixture_add(a, b) }

public func cTick() -> Int32 { fixture_tick() }

public func openSocket() -> Int32 { socket(AF_INET, SOCK_STREAM, 0) }

public func rawRead(_ fd: Int32) -> Int {
    var byte: UInt8 = 0
    return read(fd, &byte, 1)
}

public protocol Shape { func area() -> Int }

public struct Square: Shape {
    public init() {}
    public func area() -> Int { 4 }
}

public func totalArea(_ shape: any Shape) -> Int { shape.area() }
