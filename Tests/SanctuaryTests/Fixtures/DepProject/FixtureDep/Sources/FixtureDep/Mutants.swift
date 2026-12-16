import CFixture
import Foundation

// Ten functions that are pure as written. The mutation tests replace each `// MUTATE n` marker with a statement
// that performs one effect, then check that the project's `@Pure` callers are flagged.

nonisolated(unsafe) var mutantCounter = 0

public func m0(_ x: Int) -> Int {
    // MUTATE 0
    return x
}

public func m1(_ x: Int) -> Int {
    // MUTATE 1
    return x
}

public func m2(_ x: Int) -> Int {
    // MUTATE 2
    return x
}

public func m3(_ x: Int) -> Int {
    // MUTATE 3
    return x
}

public func m4(_ x: Int) -> Int {
    // MUTATE 4
    return x
}

public func m5(_ x: Int) -> Int {
    // MUTATE 5
    return x
}

public func m6(_ x: Int) -> Int {
    // MUTATE 6
    return x
}

public func m7(_ x: Int) -> Int {
    // MUTATE 7
    return x
}

public func m8(_ x: Int) -> Int {
    // MUTATE 8
    return x
}

public func m9(_ x: Int) -> Int {
    // MUTATE 9
    return x
}

public func mid0(_ x: Int) -> Int { m0(x) + 1 }
public func mid1(_ x: Int) -> Int { m1(x) + 1 }
public func mid2(_ x: Int) -> Int { m2(x) + 1 }
public func mid3(_ x: Int) -> Int { m3(x) + 1 }
public func mid4(_ x: Int) -> Int { m4(x) + 1 }
public func mid5(_ x: Int) -> Int { m5(x) + 1 }
public func mid6(_ x: Int) -> Int { m6(x) + 1 }
public func mid7(_ x: Int) -> Int { m7(x) + 1 }
public func mid8(_ x: Int) -> Int { m8(x) + 1 }
public func mid9(_ x: Int) -> Int { m9(x) + 1 }
