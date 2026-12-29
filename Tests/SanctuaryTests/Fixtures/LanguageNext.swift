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
