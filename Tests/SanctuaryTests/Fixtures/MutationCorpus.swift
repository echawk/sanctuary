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
