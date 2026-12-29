// swift-format-ignore-file
// swiftlint:disable all
import Foundation

// Features newer than Swift 6.1, read by syntax alone: a toolchain that has them is not required. See docs/language.md.
func noisy() -> Int { print("noisy"); return 1 }  // expect: log

func inlineArrayOK(_ x: [3 of Int]) -> Int { x[0] }  // expect: pure
func inlineArrayBad(_ x: [3 of Int]) -> Int { x[noisy()] }  // expect: log
struct Sized<let count: Int> { var x: InlineArray<count, Int> }
func integerParameterOK(_ s: Sized<4>) -> Int { s.x[1] }  // expect: pure
func spanOK(_ s: Span<Int>) -> Int { s[0] + s.count }  // expect: pure
func spanBad(_ s: Span<Int>) -> Int { s[noisy()] }  // expect: log
struct View: ~Escapable { @_lifetime(immortal) init() {} }  // expect: pure
@concurrent func concurrentOK() async -> Int { 1 }  // expect: pure
@concurrent func concurrentBad() async -> Int { noisy() }  // expect: log
nonisolated(nonsending) func nonsendingOK() async -> Int { 1 }  // expect: pure
nonisolated(nonsending) func nonsendingBad() async -> Int { noisy() }  // expect: log
func immediateBad() { Task.immediate { print("now") } }  // expect: log
@MainActor final class Screen { isolated deinit { print("closed") } }  // expect: log
func isolatedDeinitBad() { _ = Screen() }  // expect: log
protocol Draws { func draw() -> Int }
struct Pen { }
struct Brush: Draws { func draw() -> Int { 1 } }  // expect: pure
extension Pen: @MainActor Draws { func draw() -> Int { noisy() } }  // expect: log
func isolatedConformanceBad(_ d: any Draws) -> Int { d.draw() }  // expect: log
func `a raw name`() -> Int { noisy() }  // expect: log
func rawNameBad() -> Int { `a raw name`() }  // expect: log
func unsafeWordOK(_ x: Int) -> Int { unsafe x }  // expect: pure
func unsafeWordBad() -> Int { unsafe noisy() }  // expect: log
func sendingOK(_ x: consuming sending [Int]) -> Int { x.count }  // expect: pure
func macroBad() -> Int { #mystery(1) }  // expect: unknown
@Rewritten func macroAttachedBad() -> Int { 1 }  // expect: unknown
@Generated struct Made { var n = 1 }
func macroMembersBad(_ m: Made) -> Int { m.n }  // expect: unknown
@HTMLBuilder func builderHiddenBad() -> Int { 1 }  // expect: unknown

// Key paths to methods and initialisers (SE-0479), and coroutine accessors (SE-0474, SE-0507).
struct Step {
    var place: Int
    func plus(_ d: Int) -> Step { Step(place: place + d) }  // expect: pure
    func shout(_ d: Int) -> Int { noisy() }  // expect: log
    static func make(_ d: Int) -> Int { noisy() }  // expect: log
}
func keyPathCallOK(_ xs: [Step]) -> [Int] { xs.map(\.plus(1).place) }  // expect: pure
func keyPathLibraryOK(_ xs: [Int]) -> [Int] { xs.map(\.advanced(by: 1)) }  // expect: pure
func keyPathCallBad(_ xs: [Step]) -> [Int] { xs.map(\.shout(1)) }  // expect: log
func keyPathArgumentBad(_ xs: [Step]) -> [Int] { xs.map(\.plus(noisy()).place) }  // expect: log
func keyPathMethodBad(_ xs: [Step]) -> [(Int) -> Int] { xs.map(\.shout(_:)) }  // expect: log
func keyPathBareBad(_ xs: [Step]) -> [(Int) -> Int] { xs.map(\.shout) }  // expect: log
func keyPathTypeBad() -> KeyPath<Step.Type, Int> { \Step.Type.make(1) }  // expect: log
func keyPathMissingBad(_ xs: [Step]) -> [Int] { xs.map(\.mystery(1)) }  // expect: unknown
struct Lent {
    var kept = 0
    var plain: Int { yielding borrow { yield kept } yielding mutate { yield &kept } }  // expect: pure
    var loudRead: Int {
        yielding borrow { print("read"); yield kept }  // expect: log
        yielding mutate { yield &kept }  // expect: pure
    }
    var loudWrite: Int {
        borrow { kept }  // expect: pure
        mutate { print("write"); return &kept }  // expect: log
    }
    var older: Int {
        read { print("read"); yield kept }  // expect: log
        modify { yield &kept }  // expect: pure
    }
}
func borrowOK(_ l: Lent) -> Int { l.plain }  // expect: pure
func borrowBad(_ l: Lent) -> Int { l.loudRead }  // expect: log
func borrowOlderBad(_ l: Lent) -> Int { l.older }  // expect: log
func mutateOK(_ l: Lent) -> Int { var m = l; m.plain = 2; return m.plain }  // expect: pure
func mutateBad(_ l: Lent) -> Int { var m = l; m.loudWrite += 2; return m.plain }  // expect: log
