import Foundation

actor Counter {
    var value = 0
    let label = "counter"
    func bump() { value += 1 }
    func read() -> Int { value }
    func stamp() -> Date { Date() }
}

actor Registry {
    static var cache: [String: Int] = [:]
    var local = 0
    func touchStatic() { Registry.cache["a"] = 1 }
    func touchLocal() { local += 1 }
}

var asyncGlobal = 0

func pureAsyncHelper() async -> Int { 1 }
func clockAsyncHelper() async -> Date { Date() }
func makeStream() -> AsyncStream<Int> {
    AsyncStream { continuation in
        continuation.yield(1)
        continuation.yield(2)
        continuation.finish()
    }
}
func runBody(_ body: () async -> Int) async -> Int { await body() }

// Pure: an await or an actor hop is not an effect.
@Pure func awaitsPure() async -> Int { await pureAsyncHelper() }
@Effects(.sharedState) func awaitsActorMethod(_ c: Counter) async -> Int { await c.read() }
@Effects(.sharedState) func actorPropertyRead(_ c: Counter) async -> Int { await c.value }
@Pure func actorLetRead(_ c: Counter) -> String { c.label }
@Effects(.sharedState) func actorBump(_ c: Counter) async { await c.bump() }
@Pure func asyncLetPair() async -> Int {
    async let a = pureAsyncHelper()
    async let b = pureAsyncHelper()
    return await a + b
}
@Pure func taskGroupSum() async -> Int {
    await withTaskGroup(of: Int.self) { group in
        group.addTask { await pureAsyncHelper() }
        group.addTask { 2 }
        var sum = 0
        for await v in group { sum += v }
        return sum
    }
}
@Pure func throwingGroupSum() async throws -> Int {
    try await withThrowingTaskGroup(of: Int.self) { group in
        group.addTask { 1 }
        var sum = 0
        for try await v in group { sum += v }
        return sum
    }
}
@Pure func spawnsTasks() {
    Task { _ = await pureAsyncHelper() }
    Task.detached { _ = 1 }
}
@Pure func consumesStream() async -> Int {
    var sum = 0
    for await x in makeStream() { sum += x }
    return sum
}
@Pure func streamWithContinuation() -> AsyncStream<Int> {
    var cont: AsyncStream<Int>.Continuation?
    let stream = AsyncStream<Int> { cont = $0 }
    cont?.yield(1)
    cont?.finish()
    return stream
}
@Pure func hopsToMain() async -> Int { await MainActor.run { 1 } }
@Pure func passesAsyncClosure() async -> Int { await ignoresBody { await pureAsyncHelper() } }
func ignoresBody(_ body: () async -> Int) async -> Int { 5 }
@Effects(.sharedState) func actorStoredState(_ r: Registry) async { await r.touchLocal() }
@Pure func checkedContinuation() async -> Int {
    await withCheckedContinuation { c in c.resume(returning: 1) }
}

// Effects: inside any closure or task body counts for the enclosing function.
@Effects(.clock) func sleepsNanos() async throws { try await Task.sleep(nanoseconds: 1000) }
@Effects(.clock) func sleepsFor() async throws { try await Task.sleep(for: .seconds(1)) }
@Effects(.clock) func awaitsClock() async -> Date { await clockAsyncHelper() }
@Effects(.clock) func actorStamp(_ c: Counter) async -> Date { await c.stamp() }
@Effects(.log) func taskBodyLogs() { Task { print("x") } }
@Effects(.log) func detachedLogs() { Task.detached { print("x") } }
@Effects(.log) func groupLogs() async {
    await withTaskGroup(of: Void.self) { group in
        group.addTask { print("x") }
    }
}
@Effects(.log) func throwingGroupLogs() async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { print("x") }
    }
}
@Effects(.log) func asyncLetLogs() async {
    async let x: Void = logsAsync()
    await x
}
func logsAsync() async { print("x") }
@Effects(.log) func forAwaitLogs() async {
    for await x in makeStream() { print(x) }
}
@Effects(.clock) func mainActorClock() async -> Date { await MainActor.run { Date() } }
@Effects(.io) func closureArgumentLogs() async -> Int {
    await runBodyLoud {
        print("x")
        return 1
    }
}
func runBodyLoud(_ body: () -> Int) async -> Int { body() }
@Effects(.mutableGlobal) func globalFromTask() { Task { asyncGlobal += 1 } }
@Effects(.mutableGlobal) func staticOnActor(_ r: Registry) async { await r.touchStatic() }
@Pure func callsParameter() async -> Int { await runBody { 1 } }

// Actor isolation is not state this tool tracks: a static or global stays `.mutableGlobal`.
@MainActor var uiState = 0
@MainActor final class Screen {
    var title = ""
    static var current = 0
    func rename() { title = "x" }
    func bumpCurrent() { Screen.current += 1 }
}
@Effects(.sharedState) func renamesScreen(_ s: Screen) async { await s.rename() }
@Effects(.mutableGlobal) func bumpsScreenStatic(_ s: Screen) async { await s.bumpCurrent() }
@Effects(.mutableGlobal) func mainActorGlobal() async { await MainActor.run { uiState += 1 } }
@Pure func isolatedTask() { Task { @MainActor in _ = 1 } }
@Effects(.sharedState) func isolatedParameter(_ c: isolated Counter) -> Int { c.value }
