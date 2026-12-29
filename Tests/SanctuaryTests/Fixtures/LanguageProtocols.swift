// swift-format-ignore-file
// swiftlint:disable all
import Foundation

// Protocols, Extensions, Generics, Opaque and Boxed Types, Operators, Literals, Attributes. See docs/language.md.
func noisy() -> Int { print("noisy"); return 1 }  // expect: log

protocol Shape { var sides: Int { get }; func area() -> Int; static func unit() -> Self; init(); subscript(i: Int) -> Int { get } }
struct Square: Shape {
    let sides = 4
    func area() -> Int { noisy() }  // expect: log
    static func unit() -> Square { print("unit"); return Square() }  // expect: log
    subscript(i: Int) -> Int { noisy() }  // expect: log
}
func requirementOK(_ s: any Shape) -> Int { s.sides }  // expect: pure
func requirementBad(_ s: any Shape) -> Int { s.area() }  // expect: log
func requirementGenericBad<S: Shape>(_ s: S) -> Int { s.area() }  // expect: log
func requirementSomeBad(_ s: some Shape) -> Int { s.area() }  // expect: log
func requirementStaticBad<S: Shape>(_ s: S.Type) -> S { S.unit() }  // expect: log
func requirementSubscriptBad(_ s: any Shape) -> Int { s[0] }  // expect[index]: log; expect[syntactic]: log, random, unknown
protocol Named { var name: String { get set } }
struct Tag: Named {
    var name: String {
        get { "t" }  // expect[index]: pure; expect[syntactic]: log
        set { print(newValue) }  // expect: log
    }
}
func requirementSetterBad(_ n: inout any Named) { n.name = "x" }  // expect: log
final class Label: Titled { var title = "a" }
protocol Titled { var title: String { get } }
func requirementStoredBad(_ t: any Titled) -> String { t.title }  // expect: sharedState
public protocol Plugin { var id: Int { get }; subscript(i: Int) -> Int { get }; func run() -> Int }
func publicPropertyBad(_ p: any Plugin) -> Int { p.id }  // expect: unknown
func publicSubscriptBad(_ p: any Plugin) -> Int { p[0] }  // expect[index]: unknown; expect[syntactic]: log, random, unknown
func publicMethodBad(_ p: any Plugin) -> Int { p.run() }  // expect: unknown
protocol Greets { func greet() -> Int }
extension Greets { func greet() -> Int { noisy() }; func twice() -> Int { greet() * 2 } }  // expect: log
struct Polite: Greets {}
func defaultImplementationBad(_ p: Polite) -> Int { p.greet() }  // expect: log
extension Array where Element == Int {
    func loudSum() -> Int { noisy() }  // expect: log
    var second: Int { self[1] }  // expect[index]: pure
}
func extensionOK(_ xs: [Int]) -> Int { xs.second }  // expect[index]: pure
func extensionBad(_ xs: [Int]) -> Int { xs.loudSum() }  // expect: log
extension Array: Greets where Element: Greets {}
func conditionalBad(_ xs: [Polite]) -> Int { xs.greet() }  // expect: log

struct Stack<T> { var items: [T] = []; mutating func push(_ x: T) { items.append(x) }; var top: T? { items.last } }
func genericOK(_ s: Stack<Int>) -> Int? { var t = s; t.push(1); return t.top }  // expect[index]: pure; expect[syntactic]: log
func genericBad<T>(_ x: T, _ f: (T) -> Int) -> Int { noisy() + f(x) }  // expect: log
protocol Source { associatedtype Item; func next() -> Item }
struct Loudly: Source { func next() -> Int { noisy() } }  // expect: log
func associatedBad<S: Source>(_ s: S) -> S.Item { s.next() }  // expect: log
func opaqueOK(_ n: Int) -> some Collection { [n] }  // expect[index]: pure; expect[syntactic]: log, random
func opaqueBad() -> some Greets { print("made"); return Polite() }  // expect: log
func metatypeOK(_ x: Any) -> Bool { type(of: x) == Int.self }  // expect[index]: pure; expect[syntactic]: log

struct Vec { var x = 0; static func + (a: Vec, b: Vec) -> Vec { Vec(x: a.x + b.x) }
    static func - (a: Vec, b: Vec) -> Vec { print("-"); return a }  // expect: log
    static prefix func - (a: Vec) -> Vec { print("neg"); return a }  // expect: log
    static func -= (a: inout Vec, b: Vec) { print("-=") }  // expect: log
}
infix operator <+>: AdditionPrecedence
func <+> (a: Int, b: Int) -> Int { noisy() }  // expect: log
func operatorOK(_ a: Vec) -> Vec { a + a }  // expect[index]: pure; expect[syntactic]: log
func operatorBad(_ a: Vec) -> Vec { a - a }  // expect: log
func operatorPrefixBad(_ a: Vec) -> Vec { -a }  // expect: log
func operatorCompoundBad(_ a: Vec) -> Vec { var b = a; b -= a; return b }  // expect: log
func operatorCustomBad() -> Int { 1 <+> 2 }  // expect: log
func operatorValueBad(_ xs: [Vec]) -> Vec { xs.reduce(Vec(), -) }  // expect: log
struct Same: Equatable, Hashable, Comparable {
    var n = 0
    static func == (a: Same, b: Same) -> Bool { print("eq"); return true }  // expect: log
    static func < (a: Same, b: Same) -> Bool { _ = Date(); return true }  // expect: clock
    func hash(into h: inout Hasher) { _ = UUID() }  // expect: random
}
func equatableBad(_ xs: [Same], _ x: Same) -> Bool { xs.contains(x) }  // expect: clock, log, random
func comparableBad(_ xs: [Same]) -> [Same] { xs.sorted() }  // expect[index]: clock; expect[syntactic]: clock, log
func hashableBad(_ x: Same) -> Set<Same> { [x] }  // expect: log, random
struct Meters: ExpressibleByIntegerLiteral, ExpressibleByStringLiteral, ExpressibleByArrayLiteral {
    init(integerLiteral v: Int) { print("i") }  // expect: log
    init(stringLiteral v: String) { print("s") }  // expect: log
    init(arrayLiteral e: Int...) { print("a") }  // expect: log
}
func literalBad() -> Meters { 5 }  // expect: log
func literalStringBad() -> Meters { "x" }  // expect: log
func literalArrayBad() -> Meters { [1] }  // expect[index]: log; expect[syntactic]: log, random
extension String.StringInterpolation { mutating func appendInterpolation(loud x: Int) { print("L") } }  // expect: log
func interpolationBad() -> String { "\(loud: 3)" }  // expect: log

@propertyWrapper struct Logged {
    var wrappedValue: Int { get { print("get"); return 1 } nonmutating set { print("set") } }  // expect: log
    var projectedValue: Int { print("$"); return 1 }  // expect: log
    init(wrappedValue: Int) {}  // expect: pure
}
struct Wrapped { @Logged var a = 1 }
func wrapperReadBad(_ w: Wrapped) -> Int { w.a }  // expect: log
func wrapperWriteBad(_ w: Wrapped) { w.a = 3 }  // expect: log, sharedState
func wrapperProjectedBad(_ w: Wrapped) -> Int { w.$a }  // expect: log
func wrapperLocalBad() -> Int { @Logged var z = 1; return z }  // expect: log
func wrapperParameterBad(@Logged _ x: Int) -> Int { x }  // expect: log
@resultBuilder enum Sums {
    static func buildBlock(_ x: Int...) -> Int { noisy() }  // expect: log
    static func buildExpression(_ x: Int) -> Int { x }  // expect: pure
}
@Sums func builtBad() -> Int { 1; 2 }  // expect: log
func take(@Sums _ f: () -> Int) -> Int { f() }  // expect: pure
func builderArgumentBad() -> Int { take { 1; 2 } }  // expect: log
@dynamicMemberLookup struct Anything { subscript(dynamicMember n: String) -> Int { noisy() } }  // expect: log
func dynamicMemberBad(_ a: Anything) -> Int { a.whatever }  // expect: log
struct Inner { var depth = 0 }
@dynamicMemberLookup struct Lens {
    var inner = Inner()
    subscript<T>(dynamicMember k: KeyPath<Inner, T>) -> T { print("lens"); return inner[keyPath: k] }  // expect[index]: log; expect[syntactic]: log, random
}
func dynamicKeyPathBad(_ l: Lens) -> Int { l.depth }  // expect[index]: log; expect[syntactic]: log, random
@dynamicCallable struct Dials { func dynamicallyCall(withArguments a: [Int]) -> Int { noisy() } }  // expect: log
func dynamicCallBad(_ d: Dials) -> Int { d(1, 2) }  // expect: log
struct Numbers: Sequence, IteratorProtocol { mutating func next() -> Int? { print("n"); return nil } }  // expect: log
func sequenceLoopBad() -> Int { var t = 0; for x in Numbers() { t += x }; return t }  // expect: log
func sequenceMapBad() -> [Int] { Numbers().map { $0 } }  // expect: log
func sequenceArrayBad() -> [Int] { Array(Numbers()) }  // expect: log
func sequencePlusBad() -> [Int] { [0] + Numbers() }  // expect[index]: log; expect[syntactic]: log, random
struct Shown: CustomStringConvertible { var description: String { print("d"); return "" } }  // expect: log
func descriptionOK(_ s: Shown) -> String { "\(s)" }  // expect: pure
struct Person: Codable { var name: String }
func codableOK(_ d: Data) throws -> Int { try JSONDecoder().decode(Int.self, from: d) }  // expect: pure
struct Audited: Codable { func encode(to e: any Encoder) throws { print("enc") }; init(from d: any Decoder) throws { print("dec") } }  // expect: log
func codableBad(_ d: Data) throws -> Audited { try JSONDecoder().decode(Audited.self, from: d) }  // expect: log
struct Noted: Hashable, Codable {
    var n = 0
    static func == (a: Noted, b: Noted) -> Bool { print("eq"); return true }  // expect: log
    func hash(into h: inout Hasher) { print("hash") }  // expect: log
    init(from d: any Decoder) throws { print("decode") }  // expect: log
    func encode(to e: any Encoder) throws { print("encode") }  // expect: log
}
struct Wraps: Hashable, Codable { var inner: Noted }
enum Carries: Hashable { case one(Noted), none }
func derivedEqualBad(_ a: Wraps, _ b: Wraps) -> Bool { a == b }  // expect: log
func derivedEnumBad(_ a: Carries, _ b: Carries) -> Bool { a == b }  // expect: log
func derivedHashBad(_ a: Wraps, _ h: inout Hasher) { a.hash(into: &h) }  // expect: log
func derivedEncodeBad(_ a: Wraps, _ e: any Encoder) throws { try a.encode(to: e) }  // expect: log
func derivedDecodeBad(_ d: any Decoder) throws -> Wraps { try Wraps(from: d) }  // expect: log
