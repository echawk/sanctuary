// swift-format-ignore-file
// swiftlint:disable all
import Synchronization
import Distributed
import Foundation

// Error Handling, Concurrency, Macros, Memory Safety, Conditional Compilation. See docs/language.md.
func noisy() -> Int { print("noisy"); return 1 }  // expect: log

struct Failure: Error {}
func throwsOK(_ x: Int) throws -> Int { if x > 0 { throw Failure() }; return x }  // expect: pure
func fails() throws -> Int { print("f"); throw Failure() }  // expect: log
func tryBad() -> Int { (try? fails()) ?? 0 }  // expect: log
func catchBad() -> Int { do { return try fails() } catch { return 0 } }  // expect: log
func catchBodyBad(_ x: Int) -> Int { do { return try throwsOK(x) } catch { return noisy() } }  // expect: log
func typedThrowsOK(_ x: Int) throws(Failure) -> Int { if x > 0 { throw Failure() }; return x }  // expect: pure
func typedThrowsBad() throws(Failure) -> Int { print("t"); throw Failure() }  // expect: log
func rethrowsOK(_ f: () throws -> Int) rethrows -> Int { try f() }  // expect: pure
func resultOK(_ x: Int) -> Int { (try? Result<Int, Failure>.success(x).get()) ?? 0 }  // expect: pure

func quiet() async -> Int { 1 }  // expect: pure
func loudly() async -> Int { noisy() }  // expect: log
func awaitOK() async -> Int { await quiet() }  // expect: pure
func awaitBad() async -> Int { await loudly() }  // expect: log
func asyncLetOK() async -> Int { async let a = quiet(); return await a }  // expect: pure
func asyncLetBad() async -> Int { async let a = loudly(); return await a }  // expect: log
func taskBad() { Task { print("t") } }  // expect: log
func groupOK(_ xs: [Int]) async -> [Int: Int] {  // expect[index]: pure; expect[syntactic]: log
    await withTaskGroup(of: (Int, Int).self) { g in
        for x in xs { g.addTask { (x, await quiet()) } }
        var out: [Int: Int] = [:]
        for await (key, value) in g { out[key] = value }
        return out
    }
}
func groupBad() async { await withTaskGroup(of: Int.self) { g in g.addTask { noisy() }; await g.waitForAll() } }  // expect: log
func groupOrderBad() async -> [Int] {  // expect[index]: nondeterministic; expect[syntactic]: log, nondeterministic
    await withTaskGroup(of: Int.self) { g in
        for x in 0..<3 { g.addTask { x } }
        var out: [Int] = []
        for await x in g { out.append(x) }
        return out
    }
}
func groupFirstBad(_ g: inout TaskGroup<Int>) async -> Int { await g.next() ?? 0 }  // expect: nondeterministic
func cancelledBad() -> Bool { Task.isCancelled }  // expect: sharedState
struct Beats: AsyncSequence, AsyncIteratorProtocol {
    mutating func next() async -> Int? { print("b"); return nil }  // expect: log
    func makeAsyncIterator() -> Beats { self }  // expect: pure
}
func asyncSequenceBad() async -> Int { var n = 0; for await x in Beats() { n += x }; return n }  // expect: log
func sleepBad() async throws { try await Task.sleep(nanoseconds: 1) }  // expect: clock
actor Account {
    var total = 0
    let owner = "a"
    func add(_ n: Int) { total += n }  // expect: sharedState
    nonisolated func who() -> String { owner }  // expect: pure
}
func actorConstantOK(_ a: Account) -> String { a.owner + a.who() }  // expect: pure
func actorReadBad(_ a: Account) async -> Int { await a.total }  // expect: sharedState
func actorCallBad(_ a: Account) async { await a.add(1) }  // expect: sharedState
func actorIsolatedBad(_ a: isolated Account) { a.total = 2 }  // expect: sharedState
@globalActor actor Storage { static let shared = Storage() }
@Storage var saved = 0
@Storage func globalActorOK(_ x: Int) -> Int { x + 1 }  // expect: pure
@Storage func globalActorBad() -> Int { saved }  // expect: mutableGlobal
@MainActor func mainActorOK(_ x: Int) -> Int { x }  // expect: pure
enum Trace { @TaskLocal static var id = 0 }
func taskLocalBad() -> Int { Trace.id }  // expect: sharedState
func continuationOK() async -> Int { await withCheckedContinuation { $0.resume(returning: 1) } }  // expect: pure
func continuationBad() async -> Int { await withCheckedContinuation { $0.resume(returning: noisy()) } }  // expect: log
nonisolated(unsafe) var unchecked = 0
func nonisolatedUnsafeBad() -> Int { unchecked }  // expect: mutableGlobal

func macroOK() -> String { #function + #fileID }  // expect: pure
func pointerBad(_ p: UnsafeMutablePointer<Int>) { p.pointee = 1 }  // expect[index]: sharedState, unsafe; expect[syntactic]: sharedState, unsafe
func pointerReadBad(_ p: UnsafePointer<Int>) -> Int { p[0] }  // expect: unsafe
func bufferBad(_ xs: [Int]) -> Int { xs.withUnsafeBufferPointer { $0[0] } }  // expect: unsafe
func bitCastBad(_ x: Int) -> UInt { unsafeBitCast(x, to: UInt.self) }  // expect: unsafe
func unmanagedBad(_ o: NSObject) -> UnsafeMutableRawPointer { Unmanaged.passUnretained(o).toOpaque() }  // expect[index]: unsafe; expect[syntactic]: unknown, unsafe
func exclusiveOK(_ xs: [Int]) -> [Int] { var a = xs; a.swapAt(0, 1); swap(&a[0], &a[1]); return a }  // expect: pure
func foreignBad() -> UInt32 { arc4random_uniform(3) }  // expect: random
func conditionalOK(_ x: Int) -> Int {  // expect: pure
    #if DEBUG
        return x
    #else
        return x + 1
    #endif
}
func conditionalBad(_ x: Int) -> Int {  // expect: log
    #if os(Windows)
        return noisy()
    #else
        return x
    #endif
}
func reflectionBad(_ x: Any) -> Int { Mirror(reflecting: x).children.count }  // expect[index]: sharedState; expect[syntactic]: sharedState, unknown
func trapsOK(_ x: Int?) -> Int { x! }  // expect: pure
func runsForeverOK() -> Never { while true {} }  // expect: pure
distributed actor Peer {
    typealias ActorSystem = LocalTestingDistributedActorSystem
    distributed func ping() -> Int { 1 }  // expect: net
}
func distributedBad(_ p: Peer) async throws -> Int { try await p.ping() }  // expect: net

@available(macOS 15, *)
final class LockedSlot: Sendable {
    private let quiet = Mutex<(@Sendable () -> Int)?>(nil)  // expect[index]: pure; expect[syntactic]: unknown
    private let loud = Mutex(Kept())  // expect[index]: pure; expect[syntactic]: unknown
    struct Kept { var run: (@Sendable () -> Int)?; var count = 0 }  // expect: pure
    func setQuiet(_ f: @escaping @Sendable () -> Int) { quiet.withLock { $0 = f } }  // expect[index]: sharedState; expect[syntactic]: unknown
    func setLoud(_ f: @escaping @Sendable () -> Int) { loud.withLock { $0.run = f } }  // expect[index]: sharedState; expect[syntactic]: unknown
    func runQuiet() -> Int { quiet.withLock { $0 }?() ?? 0 }  // expect[index]: sharedState; expect[syntactic]: unknown
    func runInside() -> Int { quiet.withLock { $0?() ?? 0 } }  // expect[index]: sharedState; expect[syntactic]: unknown
    func runLoud() -> Int { let f = loud.withLock { $0.run }; return f?() ?? 0 }  // expect[index]: log, sharedState; expect[syntactic]: unknown
}
@available(macOS 15, *) func lockedStoreBad(_ s: LockedSlot) { s.setQuiet { 1 }; s.setLoud { noisy() } }  // expect[index]: log, sharedState; expect[syntactic]: log, unknown
@available(macOS 15, *) func lockedQuietBad(_ s: LockedSlot) -> Int { s.runQuiet() + s.runInside() }  // expect[index]: sharedState; expect[syntactic]: unknown
@available(macOS 15, *) func lockedLoudBad(_ s: LockedSlot) -> Int { s.runLoud() }  // expect[index]: log, sharedState; expect[syntactic]: unknown
