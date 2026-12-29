var mutantGlobal = 0

struct Point {
    var x: Int
    var y: Int
}

@Pure
func distance(_ a: Point, _ b: Point) -> Int {
    let dx = a.x - b.x
    let dy = a.y - b.y
    return dx * dx + dy * dy
}

@Pure
func classify(_ n: Int) -> String {
    if n < 0 {
        return "negative"
    } else if n == 0 {
        return "zero"
    }
    switch n % 2 {
    case 0:
        return "even"
    default:
        return "odd"
    }
}

@Pure
func total(_ xs: [Int]) -> Int {
    var sum = 0
    for x in xs {
        sum += x
    }
    return xs.map { $0 * 2 }.reduce(sum, +)
}

@Pure
func expressionBody(_ a: Int) -> Int { a + 1 }

@Effects(.log)
func trace(_ s: String) -> String {
    print(s)
    return s
}

@Effects(.io)
func umbrella(_ s: String) {
    print(s)
}

@Effects(.clock, .random)
func nondeterministic() -> Int {
    let n = Int.random(in: 0..<3)
    return n
}

struct Wallet {
    var cents: Int

    @Pure var doubled: Int { cents * 2 }

    var label: String {
        @Pure get { "wallet" }
        @Effects(.log) set { print(newValue) }
    }

    @Pure
    subscript(i: Int) -> Int {
        cents + i
    }

    @Pure
    init(cents: Int) {
        self.cents = cents
    }

    @Pure
    static func + (a: Wallet, b: Wallet) -> Wallet {
        Wallet(cents: a.cents + b.cents)
    }

    @Pure
    func adding(_ n: Int) -> Wallet {
        let next = cents + n
        return Wallet(cents: next)
    }
}

final class Handle {
    @Pure
    deinit {
        let released = 1
        _ = released
    }
}

@Pure
func useTypes(_ w: Wallet, _ h: Handle) -> Int {
    let both = w + w
    return both.doubled + both[1] + w.adding(2).cents
}

// Async code: effects inserted into task bodies, task-group closures and `for await` loops must be seen.
func asyncValue() async -> Int { 1 }

actor Ledger {
    var total = 0

    @Effects(.sharedState)
    func doubled() -> Int {
        let t = total
        return t * 2
    }

    @Effects(.sharedState)
    func add(_ n: Int) {
        total += n
    }
}

@Pure
func awaitsInLoop(_ xs: [Int]) async -> Int {
    var sum = 0
    for x in xs {
        let v = await asyncValue()
        sum += v + x
    }
    return sum
}

@Pure
func groupSum(_ xs: [Int]) async -> Int {
    await withTaskGroup(of: Int.self) { group in
        for x in xs {
            group.addTask {
                let doubled = x * 2
                return doubled
            }
        }
        var sum = 0
        for await v in group {
            sum += v
        }
        return sum
    }
}

@Pure
func throwingGroup() async throws -> Int {
    try await withThrowingTaskGroup(of: Int.self) { group in
        group.addTask {
            let v = await asyncValue()
            return v
        }
        var sum = 0
        for try await v in group {
            sum += v
        }
        return sum
    }
}

@Pure
func spawns() {
    Task {
        let n = await asyncValue()
        _ = n
    }
    Task.detached {
        let k = 1
        _ = k
    }
}

@Pure
func drains(_ stream: AsyncStream<Int>) async -> Int {
    var sum = 0
    for await x in stream {
        sum += x
    }
    return sum
}

@Pure
func pairs() async -> Int {
    async let a = asyncValue()
    async let b = asyncValue()
    let both = await a + b
    return both
}

@Effects(.sharedState)
func readsActor(_ l: Ledger) async -> Int {
    await l.add(1)
    let d = await l.doubled()
    return d + (await l.total)
}

@Pure
func onMain() async -> Int {
    await MainActor.run {
        let v = 1
        return v
    }
}
