// swift-format-ignore-file
// swiftlint:disable all
import Foundation

// Enumerations, Structures and Classes, Properties, Methods, Inheritance, Initialization, Deinitialization.
func noisy() -> Int { print("noisy"); return 1 }  // expect: log

indirect enum Tree { case leaf(Int), node(Tree, Tree) }
enum Suit: String, CaseIterable { case hearts, spades }
func enumOK(_ t: Tree) -> Int {  // expect: pure
    switch t {
    case .leaf(let n): return n
    case .node(let a, let b): return enumOK(a) + enumOK(b) + Suit.allCases.count + (Suit(rawValue: "x") == nil ? 1 : 0)
    }
}
func enumBad() -> Tree { .leaf(noisy()) }  // expect: log
enum Mode { case on; var rate: Int { noisy() }; static func make() -> Mode { print("m"); return .on } }  // expect: log
func enumMemberBad(_ m: Mode) -> Int { m.rate }  // expect: log
func enumStaticBad() -> Mode { .make() }  // expect: log

struct Point { var x = 0, y = 0; mutating func move() { x += 1 }; func shown() -> Int { noisy() } }
func structOK(_ p: Point) -> Point { var q = p; q.move(); q.x = 3; return q }  // expect: pure
func structBad(_ p: Point) -> Int { p.shown() }  // expect: log
final class Box { var v = 0; let k = 1; init() {}; func set(_ x: Int) { v = x }; func get() -> Int { v } }
func classConstantOK(_ b: Box) -> Int { b.k }  // expect: pure
func classWriteBad(_ b: Box) { b.v = 1 }  // expect: sharedState
func classReadBad(_ b: Box) -> Int { b.v }  // expect: sharedState
func classMethodBad(_ b: Box) { b.set(2) }  // expect: sharedState
func classFreshOK() -> Int { let b = Box(); b.v = 4; b.set(5); return b.get() + b.v }  // expect: pure
func classFreshLeakBad(_ out: Box) -> Int { let b = out; b.v = 4; return 1 }  // expect: sharedState
struct HasBox { let b = Box() }
func classInsideBad(_ h: HasBox) { h.b.v += 1 }  // expect: sharedState

struct Props {
    var stored = 1
    lazy var late = noisy()  // expect: log
    var computed: Int { noisy() }  // expect: log
    var both: Int {
        get { 1 }  // expect: pure
        set { print(newValue) }  // expect: log
    }
    var watched = 0 {
        willSet { print(newValue) }  // expect: log
        didSet { _ = Date() }  // expect: clock
    }
    static let shared = noisy()  // expect: log
    static var count = 0
    static let plain = 3
}
func storedOK(_ p: Props) -> Int { p.stored + Props.plain }  // expect: pure
func lazyBad(_ p: Props) -> Int { var q = p; return q.late }  // expect: log
func computedBad(_ p: Props) -> Int { p.computed }  // expect: log
func getterOK(_ p: Props) -> Int { p.both }  // expect: pure
func setterBad(_ p: Props) { var q = p; q.both = 2 }  // expect: log
func observerBad(_ p: Props) { var q = p; q.watched = 2 }  // expect: clock, log
func observerInoutBad(_ p: Props) { var q = p; bump(&q.watched) }  // expect: clock, log
func bump(_ x: inout Int) { x += 1 }  // expect: pure
func staticLetBad() -> Int { Props.shared }  // expect: log
func staticVarBad() -> Int { Props.count }  // expect: mutableGlobal
let start = Date()
var counter = 0
func globalLetBad() -> Date { start }  // expect: clock
func globalVarBad() { counter += 1 }  // expect: mutableGlobal

class Animal { var legs: Int { 4 }; func speak() -> Int { 1 }; final func fixed() -> Int { 2 }; class func kind() -> Int { 1 } }
class Dog: Animal {
    override var legs: Int { noisy() }  // expect: log
    override func speak() -> Int { super.speak() + noisy() }  // expect: log
    override class func kind() -> Int { noisy() }  // expect: log
}
func finalOK(_ a: Animal) -> Int { a.fixed() }  // expect: pure
func overrideBad(_ a: Animal) -> Int { a.speak() }  // expect: log
func overridePropertyBad(_ a: Animal) -> Int { a.legs }  // expect: log
func overrideClassBad(_ a: Animal.Type) -> Int { a.kind() }  // expect: log
open class Widget {
    public init() {}
    open func draw() -> Int { 1 }
    @available(*, deprecated) open var size: Int { 1 }
    public func area() -> Int { 1 }
}
func openMethodBad(_ w: Widget) -> Int { w.draw() }  // expect: unknown
func openPropertyBad(_ w: Widget) -> Int { w.size }  // expect: unknown
func publicMethodOK(_ w: Widget) -> Int { w.area() }  // expect: pure

struct Failable { let n: Int; init?(_ n: Int) { if n < 0 { return nil }; self.n = n } }
func initOK(_ n: Int) -> Int { Failable(n)?.n ?? 0 }  // expect: pure
class Base { let a: Int; init(a: Int) { self.a = a }; convenience init() { self.init(a: noisy()) }; required init(b: Int) { a = b } }
func initConvenienceBad() -> Base { Base() }  // expect: log
struct Seeded { var n = noisy() }  // expect: log
func initPropertyBad() -> Seeded { Seeded() }  // expect: log
struct Closed { let n: Int = { noisy() }() }  // expect: log
func initClosureBad() -> Closed { Closed() }  // expect: log
final class Closes { deinit { print("bye") } }  // expect: log
func deinitBad() -> Int { _ = Closes(); return 1 }  // expect: log
struct HasCloses { let c = Closes() }  // expect: log
func deinitNestedBad() -> Int { _ = HasCloses(); return 1 }  // expect: log
func deinitEmptiedBad(_ xs: inout [Closes]) { xs.removeAll() }  // expect: log
func deinitOverwrittenBad(_ h: inout HasCloses?) { h = nil }  // expect: log
final class Keeps { var held: Closes?; func drop() { held = nil } }  // expect: log, sharedState
func deinitPropertyBad(_ k: Keeps) { k.held = nil }  // expect: log, sharedState
func deinitReadOK(_ xs: [Closes]) -> Int { xs.count }  // expect: pure
struct Token: ~Copyable {
    let id = 1
    consuming func end() -> Int { id }
    deinit { print("t") }  // expect: log
}
func noncopyableBad() -> Int { let t = Token(); return t.id }  // expect: log
func consumingBad(_ t: consuming Token) -> Int { 1 }  // expect: log
struct Slip: ~Copyable { let id = 1; borrowing func peek() -> Int { id } }
func borrowingOK(_ s: borrowing Slip) -> Int { s.peek() }  // expect: pure
func consumeOK(_ x: [Int]) -> [Int] { let y = x; return consume y }  // expect: pure
final class Node { weak var parent: Node?; unowned let owner: Box; init(_ o: Box) { owner = o } }
func unownedOK(_ n: Node) -> Int { n.owner.k }  // expect: pure
func weakBad(_ n: Node) -> Node? { n.parent }  // expect: sharedState
struct Raw { unowned(unsafe) let box: Box }
func unownedUnsafeBad(_ r: Raw) -> Int { r.box.k }  // expect: unsafe
final class Tuned { dynamic func rate() -> Int { 1 }; @inline(__always) func fixed() -> Int { 1 } }
func dynamicBad(_ t: Tuned) -> Int { t.rate() }  // expect: unknown

struct Tracked {
    var kept: Int
    var loud: Int {
        @storageRestrictions(initializes: kept)
        init(first) { print("first"); kept = first }  // expect: log
        get { kept }  // expect: pure
        set { kept = newValue }  // expect: pure
    }
    init(_ n: Int) { loud = n }  // expect: log
}
struct Memberwise {
    var kept: Int
    var loud: Int {
        @storageRestrictions(initializes: kept)
        init(first) { print("first"); kept = first }  // expect: log
        get { kept }  // expect: pure
    }
}
func initAccessorOK(_ t: Tracked) -> Int { t.loud }  // expect: pure
func initAccessorBad() -> Tracked { Tracked(1) }  // expect: log
func initAccessorMemberwiseBad() -> Memberwise { Memberwise(loud: 1) }  // expect: log
