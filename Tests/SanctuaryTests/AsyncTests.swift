import Foundation
import SanctuaryCore
import Testing

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Fixtures")

private func text(_ name: String) throws -> String {
    try String(contentsOf: fixtures.appendingPathComponent(name + ".swift"), encoding: .utf8)
}

/// The reports for `source` in each mode: syntactic always, index when the toolchain has the library.
private func reports(_ source: String) throws -> [(mode: String, report: Report)] {
    var out = [
        (mode: "syntactic", report: Analyzer.analyze([SourceInput(path: "Async.swift", text: source)]))
    ]
    if IndexHarness.available { out.append((mode: "index", report: try IndexHarness.analyze(source))) }
    return out
}

private func inferred(_ r: Report, _ name: String) -> [String]? {
    r.functions.first { $0.name == name }?.inferred
}

/// Async code (decision 12): an effect in any closure or task body counts for the enclosing function; an
/// `await` or an actor hop is not an effect; `Task.sleep` is `.clock`; task, stream and continuation APIs
/// are pure; actor-isolated instance state is `.sharedState`, a static or global is `.mutableGlobal`.
@Suite struct AsyncCodeTests {
    /// Annotated functions whose inferred set is wider than, but covered by, what they declare.
    private static let coveredByDeclaration: [String: [String]] = [
        "closureArgumentLogs()": ["log"]
    ]

    private static let helpers: [String: [String]] = [
        "pureAsyncHelper()": [], "clockAsyncHelper()": ["clock"], "logsAsync()": ["log"],
        "makeStream()": [], "runBody(_:)": [], "runBodyLoud(_:)": [], "ignoresBody(_:)": [],
        "Counter.bump()": ["sharedState"], "Counter.read()": ["sharedState"], "Counter.stamp()": ["clock"],
        "Registry.touchLocal()": ["sharedState"], "Registry.touchStatic()": ["mutableGlobal"],
        "Screen.rename()": ["sharedState"], "Screen.bumpCurrent()": ["mutableGlobal"],
    ]

    @Test func fixtureHasTheExpectedEffectsInBothModes() throws {
        for (mode, r) in try reports(text("Async")) {
            #expect(r.parseErrors.isEmpty, "\(mode)")
            #expect(r.violationCount == 0, "\(mode): \(r.diagnostics.map(\.rendered))")
            var annotated = 0
            for f in r.functions where f.declared != nil {
                annotated += 1
                let want = Self.coveredByDeclaration[f.name] ?? (f.declared ?? [])
                #expect(f.inferred == want.sorted(), "\(mode): \(f.name) inferred \(f.inferred)")
            }
            #expect(annotated >= 35, "\(mode): the fixture should exercise many annotated functions")
            for (name, want) in Self.helpers {
                #expect(
                    inferred(r, name) == want,
                    "\(mode): \(name) inferred \(inferred(r, name) ?? ["<missing>"])")
            }
            #expect(r.index?.functionsSyntactic ?? 0 == 0)
        }
    }

    @Test func sourceAsyncSequenceRunsItsNext() throws {
        for (mode, r) in try reports(text("AsyncSequence")) {
            #expect(r.violationCount == 0, "\(mode)")
            #expect(inferred(r, "forAwaitTicker()") == ["clock"], "\(mode)")
            #expect(inferred(r, "forAwaitTickerInGroup()") == ["clock"], "\(mode)")
            // Index mode sees the iterator is a standard-library one; syntactically it is a name match.
            let stdlib = inferred(r, "forAwaitStdlib()")
            #expect(stdlib == (mode == "index" ? [] : ["clock"]), "\(mode): \(stdlib ?? [])")
        }
    }

    private func violated(_ source: String) throws -> [(mode: String, effects: Set<String>)] {
        try reports(source).map {
            ($0.mode, Set($0.report.functions.flatMap { $0.violations.map(\.effect) }))
        }
    }

    @Test func effectsInsideTaskBodiesCountForTheEnclosingFunction() throws {
        let cases: [(String, Set<String>)] = [
            ("@Pure func probe() { Task { print(1) } }", ["log"]),
            ("@Pure func probe() { Task.detached { _ = Date() } }", ["clock"]),
            (
                "@Pure func probe() async { await withTaskGroup(of: Void.self) { g in g.addTask { print(1) } } }",
                ["log"]
            ),
            (
                """
                @Pure func probe() async throws {
                    try await withThrowingTaskGroup(of: Void.self) { g in g.addTask { _ = Date() } }
                }
                """, ["clock"]
            ),
            (
                "@Pure func probe() async { async let x: Void = logs(); await x }\nfunc logs() async { print(1) }",
                ["log"]
            ),
            ("@Pure func probe() async { await MainActor.run { print(1) } }", ["log"]),
            (
                "@Pure func probe() async { for await x in AsyncStream<Int> { $0.finish() } { print(x) } }",
                ["log"]
            ),
            ("@Pure func probe() async throws { try await Task.sleep(nanoseconds: 1) }", ["clock"]),
            ("@Pure func probe() async throws { try await Task.sleep(for: .seconds(1)) }", ["clock"]),
            (
                "@Pure func probe() async throws { try await ContinuousClock().sleep(for: .seconds(1)) }",
                ["clock"]
            ),
            ("var g = 0\n@Pure func probe() { Task { g += 1 } }", ["mutableGlobal"]),
            ("actor A { static var s = 0 }\n@Pure func probe() { Task { A.s += 1 } }", ["mutableGlobal"]),
            ("actor A { func f() { print(1) } }\n@Pure func probe(_ a: A) async { await a.f() }", ["log"]),
        ]
        for (source, want) in cases {
            for (mode, got) in try violated(source) { #expect(got == want, "\(mode): \(source)") }
        }
    }

    @Test func voidContinuationResumeIsResolvedOnlyWithTypeFacts() throws {
        let source = """
            @Pure func probe() async {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in c.resume() }
            }
            """
        for (mode, got) in try violated(source) {
            // `resume()` is also `URLSessionTask.resume()`, so a name match cannot call it pure.
            #expect(got == (mode == "index" ? [] : ["unknown"]), "\(mode)")
        }
    }

    @Test func awaitAndActorHopsAloneAreNotEffects() throws {
        let source = """
            actor A { let n = 0; func bump() {}; func read() -> Int { n } }
            func helper() async -> Int { 1 }
            @Pure func probe(_ a: A) async -> Int {
                await a.bump()
                let x = await a.n
                return await a.read() + x + (await helper())
            }
            """
        for (mode, got) in try violated(source) { #expect(got.isEmpty, "\(mode)") }
    }
}
