import Foundation
import SanctuaryCore
import Testing

/// Decision 17 of `docs/design.md`: fail closed with explicit assumptions.

private func analyze(_ text: String, config: Config = Config()) -> Report {
    Analyzer.analyze([SourceInput(path: "Sources/A.swift", text: text)], config: config)
}

/// The report of the function whose name starts with `base` (`callsUnknown` matches `callsUnknown()`).
private func fn(_ r: Report, _ base: String) -> FunctionReport? {
    r.functions.first { $0.name.split(separator: "(").first.map(String.init) == base }
}

private func group(_ r: Report, _ g: DiagnosticGroup) -> [Diagnostic] {
    r.diagnostics.filter { $0.group == g }
}

/// The severities after the default flags and a strict level, as the CLI would apply them.
private func severities(_ r: Report, strict: StrictEffects, flags: [String] = []) throws -> [Diagnostic
    .Severity]
{
    let opts = try DiagnosticOptions.make(config: Config(strictEffects: strict), flags: flags)
    return DiagnosticOptions.apply(opts, to: r.diagnostics).map(\.severity)
}

/// The built `sanctuary` executable next to this package's build products, and a fresh project directory.
private struct CLIRun {
    let status: Int32
    let out: String
}

private func packageRoot() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
}

private func makeProject(_ files: [String: String]) throws -> URL {
    let dir = packageRoot().appendingPathComponent(".build/fail-closed-tests/\(UUID().uuidString)")
    for (path, text) in files {
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    return dir
}

private func runCLI(_ args: [String], in dir: URL) throws -> CLIRun {
    let process = Process()
    process.executableURL = packageRoot().appendingPathComponent(".build/debug/sanctuary")
    process.arguments = args
    process.currentDirectoryURL = dir
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return CLIRun(status: process.terminationStatus, out: String(bytes: data, encoding: .utf8) ?? "")
}

@Suite struct FailClosedTests {
    /// 1. An unknown callee in `@Pure` gives `.unknown`, an UnknownCallee error with the new wording, and only
    /// `@Effects(.unknown)` accepts it.
    @Test func unknownCalleeIsUnknownAndOnlyUnknownAcceptsIt() throws {
        let pure = analyze("@Pure\nfunc callsUnknown() { mystery(1) }\n")
        #expect(fn(pure, "callsUnknown")?.inferred == ["unknown"])
        let d = try #require(group(pure, .unknownCallee).first)
        #expect(
            d.message == "call to unknown function 'mystery(_:)' is assumed to perform '.unknown', but "
                + "'callsUnknown()' is declared @Pure")

        let io = analyze("@Effects(.io)\nfunc f() { mystery(1) }\n")
        #expect(group(io, .unknownCallee).count == 1)

        let unknown = analyze("@Effects(.unknown)\nfunc f() { mystery(1) }\n")
        #expect(unknown.diagnostics.allSatisfy { $0.severity != .error })
        #expect(unknown.violationCount == 0)
    }

    /// 2. A public unannotated protocol call gives `.unknown`: a warning at the call, and an UnknownEffect error
    /// in a `@Pure` caller.
    @Test func publicProtocolCallIsUnknownWithWarningAndError() throws {
        let r = analyze(
            """
            public protocol Worker { func work() -> Int }
            @Pure
            func run(_ w: Worker) -> Int { w.work() }

            """)
        #expect(fn(r, "run")?.inferred == ["unknown"])
        let warning = try #require(group(r, .unannotatedProtocolRequirement).first)
        #expect(warning.severity == .warning)
        #expect(warning.message.hasSuffix("; assuming '.unknown'"))
        let error = try #require(group(r, .unknownEffect).first)
        #expect(error.severity == .error)
        #expect(error.message.hasPrefix("'run(_:)' is declared @Pure but reaches '.unknown' through '"))
        #expect(error.message.hasSuffix("(unannotated requirement of public protocol 'Worker')"))
    }

    /// 3. A stored closure call is `.unknown`.
    @Test func storedClosureCallIsUnknown() {
        let r = analyze(
            """
            struct Store { let handler: () -> Int }
            @Pure
            func call(_ s: Store) -> Int { s.handler() }

            """)
        #expect(fn(r, "call")?.inferred == ["unknown"])
        #expect(group(r, .unknownCallee).count == 1)
    }

    /// 4. Real I/O is still `.io` and accepted by `@Effects(.io)`.
    @Test func readLineIsIoAndAcceptedByIo() {
        let accepted = analyze("@Effects(.io)\nfunc read() -> String? { readLine() }\n")
        #expect(fn(accepted, "read")?.inferred == ["io"])
        #expect(accepted.violationCount == 0)

        let rejected = analyze("@Pure\nfunc read() -> String? { readLine() }\n")
        #expect(rejected.violationCount == 1)
        #expect(group(rejected, .unknownCallee).isEmpty)
    }

    /// 5. `@Effects(.unknown)` allows `.clock`.
    @Test func unknownAllowsClock() {
        let r = analyze("@Effects(.unknown)\nfunc now() -> Date { Date() }\n")
        #expect(fn(r, "now")?.inferred == ["clock"])
        #expect(r.violationCount == 0)
    }

    /// 6a. minimal downgrades the unknown groups to warnings; targeted keeps them errors.
    @Test func minimalDowngradesAndTargetedErrors() throws {
        let source = "@Pure\nfunc callsUnknown() { mystery(1) }\n"
        #expect(try severities(analyze(source), strict: .minimal) == [.warning])
        #expect(try severities(analyze(source), strict: .targeted) == [.error])
    }

    /// 6b. complete requires annotations in every analysed file and makes a missing annotation an error.
    @Test func completeRequiresAnnotationsEverywhere() throws {
        let source = "func loose() -> Int { 1 }\n"
        #expect(try severities(analyze(source), strict: .targeted).isEmpty)
        let complete = analyze(source, config: Config(strictEffects: .complete))
        #expect(complete.diagnostics.map(\.group) == [.missingEffectAnnotation])
        #expect(try severities(complete, strict: .complete) == [.error])
    }

    /// 6c. `-Werror UnknownCallee` re-raises the warnings that minimal downgraded.
    @Test func minimalWithWerrorReRaises() throws {
        let r = analyze(
            "@Pure\nfunc callsUnknown() { mystery(1) }\n", config: Config(strictEffects: .minimal))
        #expect(try severities(r, strict: .minimal, flags: ["-Werror", "UnknownCallee"]) == [.error])
    }

    /// 6d. An invalid level is a usage error (exit 2).
    @Test func invalidStrictLevelExitsTwo() throws {
        let dir = try makeProject(["Sources/A.swift": "@Pure\nfunc f() {}\n"])
        let run = try runCLI(["check", "-strict-effects=loud", "Sources"], in: dir)
        #expect(run.status == 2)
        #expect(run.out.contains("invalid -strict-effects level 'loud'"))
    }

    /// 7. `@Pure(unchecked:)` over a body calling `Date()`: no violation inside, callers see pure, and the function
    /// is listed as an assumption. An empty reason is an error.
    @Test func uncheckedPureHidesBodyAndIsListed() {
        let r = analyze(
            """
            @Pure(unchecked: "reads the wall clock only for logging")
            func stamp() -> Double { Date().timeIntervalSince1970 }
            @Pure
            func caller() -> Double { stamp() }

            """)
        #expect(fn(r, "stamp")?.violations.isEmpty == true)
        #expect(r.violationCount == 0)
        #expect(fn(r, "caller")?.inferred == [])
        let listed = r.trust.assumptions.filter { $0.kind == "unchecked" }
        #expect(listed.map(\.symbolOrFunction) == ["stamp()"])
        #expect(listed.first?.reason == "reads the wall clock only for logging")

        let empty = analyze("@Pure(unchecked: \"  \")\nfunc f() -> Int { 1 }\n")
        #expect(group(empty, .invalidAnnotation).first?.message == "'unchecked' requires a non-empty reason")
    }

    /// 8. `@Effects(.db, unchecked:)`: callers see exactly `.db`.
    @Test func uncheckedEffectsSetIsWhatCallersSee() {
        let r = analyze(
            """
            @Effects(.db, unchecked: "writes through the vendored driver")
            func save() -> Int { print("x"); return 1 }
            @Pure
            func bad() -> Int { save() }
            @Effects(.db)
            func fine() -> Int { save() }

            """)
        #expect(fn(r, "fine")?.violations.isEmpty == true)
        #expect(fn(r, "bad")?.violations.map(\.effect) == ["db"])
        #expect(fn(r, "save")?.violations.isEmpty == true)
    }

    /// 9. `assume:` with a wildcard and an exact symbol; a missing reason is a config error (exit 2) and the
    /// entries are listed as assumptions.
    @Test func assumeEntriesWildcardAndExactAreListed() throws {
        let yaml = """
            assume:
              - symbol: CGMP.__gmpz_*
                effects: []
                reason: GMP arithmetic on values only
              - symbol: Native.call
                effects: []
                reason: pure C helper
            """
        let config = try Config.parse(yaml: yaml)
        let r = analyze(
            """
            @Pure
            func add() -> Int { CGMP.__gmpz_add(1) }
            @Pure
            func native() -> Int { Native.call(1) }

            """, config: config)
        #expect(r.violationCount == 0)
        #expect(fn(r, "add")?.inferred == [])
        #expect(fn(r, "native")?.inferred == [])
        let listed = r.trust.assumptions.filter { $0.kind == "assume" }.map(\.symbolOrFunction)
        #expect(listed == ["CGMP.__gmpz_*", "Native.call"])

        #expect(throws: Config.ConfigError.self) {
            try Config.parse(yaml: "assume:\n  - symbol: X.y\n    effects: []\n    reason: \"\"\n")
        }
        let dir = try makeProject([
            "Sources/A.swift": "@Pure\nfunc f() -> Int { 1 }\n",
            "cfg.yml": "assume:\n  - symbol: X.y\n    effects: []\n",
        ])
        let run = try runCLI(["check", "--config", "cfg.yml", "Sources"], in: dir)
        #expect(run.status == 2)
    }

    /// 10. A violation whose path passes through an assumption gets the "via assumption" note.
    @Test func violationThroughAssumptionGetsNote() throws {
        let config = Config(assume: [
            .init(symbol: "Native.*", effects: ["net"], reason: "C HTTP helper")
        ])
        let r = analyze("@Pure\nfunc f() -> Int { Native.call(1) }\n", config: config)
        let v = try #require(r.diagnostics.first)
        #expect(v.group == .undeclaredEffect)
        #expect(v.notes.map(\.message).contains("via assumption 'Native.*' (reason: C HTTP helper)"))
    }

    /// 11. The `assumptions` subcommand prints one line per assumption and the count; `--all` adds built-ins.
    @Test func assumptionsSubcommandPrintsAndAllAddsBuiltins() throws {
        let dir = try makeProject([
            "Sources/A.swift":
                "@Pure(unchecked: \"clock only for logs\")\nfunc stamp() -> Double { Date().timeIntervalSince1970 }\n",
            "cfg.yml": "assume:\n  - symbol: CGMP.__gmpz_*\n    effects: []\n    reason: GMP values\n",
        ])
        let plain = try runCLI(["assumptions", "--config", "cfg.yml", "Sources"], in: dir)
        #expect(plain.status == 0)
        #expect(plain.out.contains("unchecked 'stamp()' effects=[] reason: clock only for logs"))
        #expect(plain.out.contains("assume 'CGMP.__gmpz_*' effects=[] reason: GMP values"))
        #expect(plain.out.contains("convention: text conversions are pure"))
        // The entry names code the analysed paths do not contain, so it is reported as unused.
        #expect(plain.out.contains("warning: assume entry 'CGMP.__gmpz_*' matched nothing"))
        #expect(plain.out.hasSuffix("sanctuary: 3 assumptions, 1 unused\n"))
        #expect(!plain.out.contains("builtin"))

        let all = try runCLI(["assumptions", "--all", "--config", "cfg.yml", "Sources"], in: dir)
        #expect(all.out.contains("builtin "))
        #expect(all.out.contains("(including built-in entries)"))
    }

    /// 12. A misspelled effect is the InvalidEffectName group.
    @Test func misspelledEffectIsInvalidEffectName() throws {
        let r = analyze("@Effects(.dbb)\nfunc f() {}\n")
        let d = try #require(group(r, .invalidEffectName).first)
        #expect(d.message == "unknown effect '.dbb' on 'f()'")
        #expect(group(r, .unknownEffect).isEmpty)
    }

    /// 13. A mutable global read in `@Pure` is worded as an access, not as a call.
    @Test func mutableGlobalWordingIsAccess() throws {
        let r = analyze(
            """
            var counter = 0
            @Pure
            func bump() -> Int { counter += 1; return counter }

            """)
        let d = try #require(group(r, .undeclaredEffect).first)
        #expect(
            d.message
                == "access to 'counter' performs effect '.mutableGlobal', but 'bump()' is declared @Pure")
    }

    /// 14. The summary line prints the warning count.
    @Test func summaryLineCountsWarnings() throws {
        let dir = try makeProject([
            "Sources/A.swift": "func loose() -> Int { 1 }\n",
            "cfg.yml": "require_annotations: [\"**\"]\n",
        ])
        let run = try runCLI(["check", "--config", "cfg.yml", "Sources"], in: dir)
        #expect(run.out.contains("0 violations, 1 warnings, 0 parse errors"))
    }
}
