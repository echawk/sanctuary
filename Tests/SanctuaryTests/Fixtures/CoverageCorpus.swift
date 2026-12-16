import Foundation

// Mutation corpus for constructs that run code the syntax does not show. A declaration marked
// `// mutate: a, b` is not annotated itself: effects are inserted into its body and the `@Pure` drivers
// named after the marker must report them. Annotated functions are mutated in their own bodies as usual.

var mutantGlobal = 0

// Framework callbacks: ordering, hashing, equality, coding, iteration and description.
struct Rank: Comparable, Hashable, Codable, CustomStringConvertible {
    var n: Int

    static func < (a: Rank, b: Rank) -> Bool {  // mutate: sortsRanks, minRank
        a.n < b.n
    }

    static func == (a: Rank, b: Rank) -> Bool {  // mutate: setHasRank
        a.n == b.n
    }

    func hash(into hasher: inout Hasher) {  // mutate: setHasRank, keyedByRank
        hasher.combine(n)
    }

    init(n: Int) { self.n = n }

    init(from decoder: Decoder) throws {  // mutate: decodesRank
        let c = try decoder.singleValueContainer()
        n = try c.decode(Int.self)
    }

    func encode(to encoder: Encoder) throws {  // mutate: encodesRank
        var c = encoder.singleValueContainer()
        try c.encode(n)
    }

    var description: String {  // mutate: interpolatesRank, describesRank
        "rank"
    }
}

@Pure
func sortsRanks(_ xs: [Rank]) -> [Rank] { xs.sorted() }

@Pure
func minRank(_ xs: [Rank]) -> Rank? { xs.min() }

@Pure
func setHasRank(_ s: Set<Rank>, _ r: Rank) -> Bool { s.contains(r) }

@Pure
func keyedByRank(_ r: Rank) -> [Rank: Int] { [r: 1] }

@Pure
func decodesRank(_ d: Data) -> Rank? { try? JSONDecoder().decode(Rank.self, from: d) }

@Pure
func encodesRank(_ r: Rank) -> Data? { try? JSONEncoder().encode(r) }

@Pure
func interpolatesRank(_ r: Rank) -> String { "\(r)" }

@Pure
func describesRank(_ r: Rank) -> String { String(describing: r) }

struct Countdown: Sequence {
    var n: Int

    func makeIterator() -> CountdownIterator {  // mutate: drainsCountdown
        CountdownIterator(n: n)
    }
}

struct CountdownIterator: IteratorProtocol {
    var n: Int

    mutating func next() -> Int? {  // mutate: drainsCountdown
        guard n > 0 else { return nil }
        n -= 1
        return n
    }
}

@Pure
func drainsCountdown(_ c: Countdown) -> Int {
    var sum = 0
    for x in c { sum += x }
    return sum
}

// Property wrappers: the accessors and the wrapper initialiser run at every read, write and construction.
@propertyWrapper
struct Clamped {
    private var stored: Int

    init(wrappedValue: Int) {  // mutate: makesHolder
        stored = wrappedValue
    }

    var wrappedValue: Int {
        get {  // mutate: readsHolder
            stored
        }
        set {  // mutate: writesHolder
            stored = newValue
        }
    }

    var projectedValue: Int {  // mutate: readsProjected
        stored
    }
}

struct Holder {
    @Clamped var level = 1
    var tick = 0 {
        didSet {  // mutate: setsTick
            _ = tick
        }
        willSet {  // mutate: setsTick
            _ = newValue
        }
    }
}

@Pure
func makesHolder() -> Holder { Holder() }

@Pure
func readsHolder(_ h: Holder) -> Int { h.level }

@Pure
func writesHolder(_ h: inout Holder) { h.level = 2 }

@Pure
func readsProjected(_ h: Holder) -> Int { h.$level }

@Pure
func setsTick(_ h: inout Holder) { h.tick = 3 }

// Result builders: the builder's methods run for every closure passed to a builder parameter.
@resultBuilder
enum Lines {
    static func buildBlock(_ parts: String...) -> [String] {  // mutate: buildsLines
        parts
    }
}

func lines(@Lines _ body: () -> [String]) -> [String] { body() }

// Not annotated: an inserted statement is not a valid builder element, so only the builder is mutated.
func buildsRaw() -> [String] {
    lines {
        "a"
        "b"
    }
}

@Pure
func buildsLines() -> [String] { buildsRaw() }

// Declarations with their own bodies.
struct Adder {
    var by: Int

    func callAsFunction(_ x: Int) -> Int {  // mutate: callsAdder
        x + by
    }
}

@Pure
func callsAdder(_ a: Adder) -> Int { a(3) }

enum Level: Int, CaseIterable {
    case low
    case high

    var label: String {  // mutate: labelsLevel
        switch self {
        case .low: return "low"
        case .high: return "high"
        }
    }
}

@Pure
func labelsLevel(_ l: Level) -> String { l.label }

@Pure
func usesDefer(_ n: Int) -> Int {
    var r = 0
    defer { r += 1 }
    return n + r
}

@Pure
func localFunction(_ n: Int) -> Int {
    func twice(_ x: Int) -> Int { x * 2 }
    return twice(n)
}

@Pure
func guardsAndLoops(_ xs: [Int]) -> Int {
    guard !xs.isEmpty else { return 0 }
    var sum = 0
    outer: for x in xs {
        switch x {
        case 0: continue outer
        case let v where v > 100: break outer
        default: sum += x
        }
    }
    return sum
}

@Pure
func capturesInClosure(_ xs: [Int]) -> [Int] {
    var total = 0
    let add: (Int) -> Int = { x in
        total += x
        return total
    }
    return xs.map(add)
}
