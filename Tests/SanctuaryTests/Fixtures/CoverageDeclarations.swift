import Foundation

// Declaration forms a real-world codebase uses: enums with payloads, synthesised conformances, observers, operators, subscripts,
// existentials, singletons, `deinit`, `defer`, typed throws, default arguments, local types, callAsFunction.

enum Shape {
    case circle(Double)
    case rect(Double, Double)
    var area: Double {  // expect: pure
        switch self {
        case .circle(let r): return r * r * 3
        case .rect(let w, let h): return w * h
        }
    }
}
func makesShape() -> Shape { .rect(1, 2) }  // expect: pure
func matches(_ s: Shape) -> Double {  // expect: pure
    if case .circle(let r) = s { return r }
    return 0
}

enum Level: String, CaseIterable, Sendable { case low, high }
func levels() -> [Level] { Level.allCases }  // expect: pure
func rawLevel() -> Level? { Level(rawValue: "low") }  // expect: pure

struct Account {
    var id: Int
    var tags: [String] = []
}
func makesAccount() -> Account { Account(id: 1) }  // expect: pure

struct Rate: Hashable, Codable, Sendable { var bp: Int }
func hashesRate(_ r: Rate) -> Int { r.hashValue }  // expect: pure
func decodesRate(_ d: Data) throws -> Rate { try JSONDecoder().decode(Rate.self, from: d) }  // expect: pure
func rateSet(_ rs: [Rate]) -> Set<Rate> { Set(rs) }  // expect: pure

func defers() -> Int {  // expect: clock
    var n = 0
    defer { n += Int(Date().timeIntervalSince1970) }
    return n
}

struct Counter {
    var value = 0
    var watched = 0 {
        didSet {  // expect: log
            print(watched)
        }
    }
}
func addTo(_ n: inout Int) { n += 1 }  // expect: pure
func callsInout() -> Int {  // expect: log
    var c = Counter()
    addTo(&c.watched)
    return c.watched
}
func callsInoutPlain() -> Int {  // expect: pure
    var c = Counter()
    addTo(&c.value)
    return c.value
}

infix operator <+> : AdditionPrecedence
struct Vec2 {
    var x: Int
    static func <+> (a: Vec2, b: Vec2) -> Vec2 {  // expect: clock
        _ = Date()
        return Vec2(x: a.x + b.x)
    }
}
func addsV(_ a: Vec2, _ b: Vec2) -> Vec2 { a <+> b }  // expect: clock

struct Grid {
    subscript(i: Int) -> Int { Int(Date().timeIntervalSince1970) + i }  // expect: clock
}
func readsGrid(_ g: Grid) -> Int { g[1] }  // expect: clock

protocol Shout { func shout() -> String }
struct Loudly: Shout {
    func shout() -> String {  // expect: log
        print("!")
        return "!"
    }
}
func genericDispatch<T: Shout>(_ t: T) -> String { t.shout() }  // expect: log
func someParam(_ s: some Shout) -> String { s.shout() }  // expect: log
func anyParam(_ s: any Shout) -> String { s.shout() }  // expect: log
extension Array: Shout where Element == String {
    func shout() -> String { joined() }  // expect: pure
}

final class Resource {
    deinit {  // expect: log
        print("bye")
    }
}
func makesResource() -> Resource { Resource() }  // expect: log

final class Owner {
    weak var peer: Owner?
    var callback: (() -> Void)?
    func attach() { callback = { [weak self] in _ = self?.peer } }  // expect: pure
}

final class Config {
    static let shared = Config()
    static let stamp = Int(Date().timeIntervalSince1970)
    static var counter = 0
    var level = 1
    lazy var born: Int = Int(Date().timeIntervalSince1970)
}
func readsShared() -> Int { Config.shared.level }  // expect: pure
func readsStamp() -> Int { Config.stamp }  // expect: clock
func bumpsCounter() { Config.counter += 1 }  // expect: mutableGlobal
func readsLazy(_ c: Config) -> Int { c.born }  // expect: clock

enum Oops: Error { case bad }
func typed(_ x: Int) throws(Oops) -> Int {  // expect: pure
    if x < 0 { throw .bad }
    return x
}
func usesTyped() -> Int { (try? typed(1)) ?? 0 }  // expect: pure
func catches() -> Int {  // expect: pure
    do { return try typed(-1) } catch { return -1 }
}

func withDefault(_ x: Int = Int(Date().timeIntervalSince1970)) -> Int { x }  // expect: clock
func usesDefault() -> Int { withDefault() }  // expect: clock
func passesArgument() -> Int { withDefault(3) }  // expect: clock

struct Adder {
    var base: Int
    func callAsFunction(_ n: Int) -> Int {  // expect: clock
        _ = Date()
        return base + n
    }
}
func callsAdder(_ a: Adder) -> Int { a(3) }  // expect[index]: clock; expect[syntactic]: clock, unknown

func localType() -> Int {  // expect: clock
    struct Local { func now() -> Int { Int(Date().timeIntervalSince1970) } }
    return Local().now()
}
func localEnum() -> String {  // expect: pure
    enum Keys: String { case alpha }
    return Keys.alpha.rawValue
}
