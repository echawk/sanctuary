import Foundation
import Testing

@testable import SanctuaryCore

/// `sanctuary annotate`. Most cases run the syntactic analysis on in-memory sources; the round trip
/// re-analyses the rewritten text with `check`'s code path. One suite runs the real CLI over files.
private let requireAll = parsedConfig(yaml: "require_annotations: [\"**\"]")

/// The config of a constant YAML text; a failure would be a bug in the test, so it falls back to the default.
private func parsedConfig(yaml: String) -> Config { (try? Config.parse(yaml: yaml)) ?? Config() }

/// Plans the annotations of one file and returns the plan (the file is named `Sample.swift`).
private func plan(_ text: String, only: [String] = [], config: Config = requireAll) -> AnnotatePlan {
    let (_, sites) = Analyzer.analyzeWithSites(
        [SourceInput(path: "Sample.swift", text: text)], config: config)
    return Annotator.plan([SourceInput(path: "Sample.swift", text: text)], sites: sites, only: only)
}

/// The text `annotate` writes for `text`, or `text` when nothing is planned.
private func rewritten(_ text: String) -> String {
    plan(text).rewritten["Sample.swift"] ?? text
}

/// Runs `check`'s analysis over `text` with the same config.
private func check(_ text: String, config: Config = requireAll) -> Report {
    Analyzer.analyze([SourceInput(path: "Sample.swift", text: text)], config: config)
}

@Suite struct AnnotateTests {
    // MARK: placement and output

    /// Placement: the doc comment stays above, `@discardableResult` and `@MainActor` stay, the annotation goes
    /// between the attributes and the first modifier, `import Sanctuary` is added once, and a property gets one
    /// annotation on its `var`.
    @Test func placementKeepsDocCommentsAndAttributes() {
        #expect(rewritten(Self.placementInput) == Self.placementOutput)
    }

    static let placementInput = """
        import Foundation

        /// Doc comment.
        @discardableResult
        public func stamp() -> Date {
            Date()
        }

        struct Clock {
            /// Doc for now.
            var now: Double {
                Date().timeIntervalSince1970
            }

            @MainActor
            init() {}
        }

        """
    static let placementOutput = """
        import Foundation
        import Sanctuary

        /// Doc comment.
        @discardableResult
        @Effects(.clock)
        public func stamp() -> Date {
            Date()
        }

        struct Clock {
            /// Doc for now.
            @Effects(.clock)
            var now: Double {
                Date().timeIntervalSince1970
            }

            @MainActor
            @Pure
            init() {}
        }

        """

    @Test func dryRunLinesAndSummary() {
        let p = plan(
            """
            import Sanctuary
            func pure(_ x: Int) -> Int { x + 1 }
            func clock() -> Double { Date().timeIntervalSince1970 }
            func mystery2() { mystery() }
            """)
        #expect(
            p.outputLines == [
                "Sample.swift:2: pure(_:) -> @Pure",
                "Sample.swift:3: clock() -> @Effects(.clock)",
                "unknown: Sample.swift:4 mystery2() (first unknown callee: mystery())",
            ])
        #expect(
            p.summary
                == "annotate: 2 declarations (1 @Pure, 1 @Effects), 1 left unannotated (unknown), 1 files")
        // Nothing is inserted above the unknown declaration.
        #expect(p.rewritten["Sample.swift"]?.contains("@Effects(.unknown)") == false)
        #expect(p.rewritten["Sample.swift"]?.contains("import Sanctuary\n") == true)
        #expect(
            p.rewritten["Sample.swift"]?.components(separatedBy: "import Sanctuary").count == 2, "added once")
    }

    // MARK: invariants

    /// Round trip: after `annotate --write`, `check` reports no UndeclaredEffect and no MissingEffectAnnotation,
    /// except for the declarations listed as unknown.
    @Test func roundTripLeavesNoUndeclaredOrMissing() {
        let text = """
            import Foundation

            func stamp() -> Double { Date().timeIntervalSince1970 }
            func load() throws -> String { try String(contentsOfFile: "x") }
            struct Store {
                var total: Int { stamp() > 0 ? 1 : 0 }
                func pure(_ x: Int) -> Int { x + 1 }
                func loose() -> Int { notDefinedAnywhere() }
            }
            func mystery() -> Int { unknownThing() }
            func unknownThing() -> Int { 1 }
            """
        let p = plan(text)
        #expect(p.unknown.count == 1 && p.unknown[0].callee == "notDefinedAnywhere()")
        let after = check(p.rewritten["Sample.swift"] ?? text)
        let undeclared = after.diagnostics.filter { $0.group == .undeclaredEffect }
        #expect(undeclared.isEmpty, "\(undeclared.map(\.rendered))")
        let missing = after.diagnostics.filter { $0.group == .missingEffectAnnotation }.map(\.message)
        #expect(
            missing.count == 1 && missing[0].contains("loose"),
            "only the unknown declaration stays unannotated")
    }

    /// Idempotent: a second run over the written text plans nothing, so the bytes do not change.
    @Test func secondRunChangesNothing() {
        let text = "func stamp() -> Double { Date().timeIntervalSince1970 }\nfunc pure() -> Int { 1 }\n"
        let once = rewritten(text)
        let again = plan(once)
        #expect(again.edits.isEmpty)
        #expect(again.rewritten.isEmpty)
        #expect(rewritten(once) == once)
    }

    /// It bites afterwards: a `@Pure` written by the tool that later gains `Date()` is an UndeclaredEffect `.clock`.
    @Test func bitesAfterwards() {
        let annotated = rewritten("func answer() -> Int { 42 }\n")
        #expect(annotated.contains("@Pure\nfunc answer"))
        let edited = annotated.replacingOccurrences(of: "{ 42 }", with: "{ _ = Date(); return 42 }")
        let r = check(edited)
        let d = r.diagnostics.first { $0.group == .undeclaredEffect }
        #expect(d != nil)
        #expect(r.functions.first { $0.name.hasPrefix("answer(") }?.violations.map(\.effect) == ["clock"])
    }

    /// Implied effects are dropped: file I/O and `readLine` infer `{fs, io}`, which becomes `@Effects(.fs)`.
    @Test func impliedEffectsAreDropped() {
        let text = """
            func load() -> String {
                (try? String(contentsOfFile: "x")) ?? (readLine() ?? "")
            }
            """
        let r = check(text)
        let inferred = r.functions.first { $0.name.hasPrefix("load(") }?.inferred ?? []
        #expect(inferred.contains("fs") && inferred.contains("io"), "the raw set is {fs, io}: \(inferred)")
        #expect(plan(text).edits.map(\.annotation) == ["@Effects(.fs)"])
    }

    @Test func minimalDropsImpliedEffects() {
        let model = EffectModel(userEffects: ["weather": ["net"]])
        #expect(model.minimal(["fs", "io"]) == ["fs"])
        #expect(model.minimal(["clock", "fs", "io"]) == ["clock", "fs"])
        #expect(model.minimal(["net", "weather"]) == ["weather"])
        #expect(model.minimal(["random", "clock"]) == ["clock", "random"])
    }

    // MARK: what is skipped

    @Test func protocolRequirementsAndLocalFunctionsAreUntouched() {
        let text = """
            protocol Source {
                func next() -> Int
            }
            func outer() -> Int {
                func local() -> Int { 1 }
                let f = { () -> Int in 2 }
                return local() + f()
            }
            """
        let p = plan(text)
        #expect(p.edits.map(\.name) == ["outer()"])
        let out = p.rewritten["Sample.swift"] ?? ""
        #expect(out.contains("    func next() -> Int"), "protocol requirement unchanged")
        #expect(out.contains("    func local() -> Int { 1 }"), "local function unchanged")
    }

    @Test func existingAnnotationsAndDefaultPureAreCovered() {
        let text = """
            @Pure func a() -> Int { 1 }
            @Effects(.clock) func b() -> Double { Date().timeIntervalSince1970 }
            func c() -> Int { 3 }
            """
        #expect(plan(text).edits.map(\.name) == ["c()"])
        let config = parsedConfig(
            yaml: "require_annotations: [\"**\"]\ndefault_pure: [\"Sample.swift\"]\n")
        #expect(plan(text, config: config).edits.isEmpty, "default_pure covers c()")
    }

    @Test func onlyRestrictsTheEditedFiles() {
        let inputs = [
            SourceInput(path: "Sources/A/A.swift", text: "func a() -> Int { 1 }\n"),
            SourceInput(path: "Sources/B/B.swift", text: "func b() -> Int { 2 }\n"),
        ]
        let (_, sites) = Analyzer.analyzeWithSites(inputs, config: requireAll)
        let p = Annotator.plan(inputs, sites: sites, only: ["Sources/A/**"])
        #expect(Set(p.rewritten.keys) == ["Sources/A/A.swift"])
        #expect(p.edits.map(\.file) == ["Sources/A/A.swift"])
        #expect(
            Annotator.plan(inputs, sites: sites).rewritten.count == 2, "without --only every file is edited")
    }

    // MARK: index mode

    @Test(.enabled(if: IndexHarness.available)) func indexModeAnnotatesTheResolvedEffect() throws {
        let source = """
            func stamp() -> Int {
                _ = Date()
                return 1
            }
            func pure() -> Int { 2 }
            """
        let (report, sites, file) = try IndexHarness.analysis(source, config: requireAll)
        #expect(report.parseErrors.isEmpty)
        let input = [SourceInput(path: file, text: source)]
        let p = Annotator.plan(input, sites: sites)
        #expect(p.edits.map(\.annotation) == ["@Effects(.clock)", "@Pure"])
        #expect(p.rewritten[file]?.contains("@Effects(.clock)\nfunc stamp") == true)
    }

    // MARK: the CLI over files

    /// The annotated text passes the repo swift-format config under `--strict`, unchanged (the CI gate).
    @Test func annotatedOutputPassesSwiftFormat() throws {
        let config = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("server/.swift-format")
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/annotate-tests/\(UUID().uuidString)")
        defer { Cleanup.remove(dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("Formatted.swift")
        let text = """
            import Foundation

            /// Doc comment.
            @discardableResult
            public func stamp() -> Date {
                Date()
            }

            struct Clock {
                /// Doc for now.
                var now: Double {
                    Date().timeIntervalSince1970
                }

                @MainActor
                init() {}
            }

            """
        let annotated = rewritten(text)
        try annotated.write(to: file, atomically: true, encoding: .utf8)
        let lint = try runAnnotate(
            URL(fileURLWithPath: "/usr/bin/xcrun"),
            ["swift-format", "lint", "--strict", "--configuration", config.path, file.path], in: dir)
        #expect(lint.status == 0, "\(lint.out)")
        #expect(lint.out.isEmpty, "\(lint.out)")
    }

    /// The CLI writes the same bytes on a second run, and `check` on the written files reports no
    /// UndeclaredEffect and no MissingEffectAnnotation.
    @Test func cliWriteIsIdempotentOnFiles() throws {
        let binary = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/debug/sanctuary")
        guard FileManager.default.fileExists(atPath: binary.path) else { return }
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/annotate-tests/\(UUID().uuidString)")
        defer { Cleanup.remove(dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "require_annotations: [\"**\"]\n".write(
            to: dir.appendingPathComponent(".sanctuary.yml"), atomically: true, encoding: .utf8)
        let file = dir.appendingPathComponent("Sample.swift")
        try
            "import Foundation\n\nfunc stamp() -> Double { Date().timeIntervalSince1970 }\n\nfunc pure() -> Int { 1 }\n"
            .write(to: file, atomically: true, encoding: .utf8)

        let first = try runAnnotate(binary, ["annotate", "--write", "Sample.swift"], in: dir)
        #expect(first.status == 0, "\(first.out)")
        let afterFirst = try Data(contentsOf: file)
        #expect((String(bytes: afterFirst, encoding: .utf8) ?? "").contains("@Effects(.clock)\nfunc stamp"))

        let second = try runAnnotate(binary, ["annotate", "--write", "Sample.swift"], in: dir)
        #expect(second.status == 0)
        #expect(second.out.hasSuffix("0 files\n"), "\(second.out)")
        #expect(try Data(contentsOf: file) == afterFirst, "a second run changes no byte")

        let checked = try runAnnotate(
            binary, ["check", "--config", ".sanctuary.yml", "Sample.swift"], in: dir)
        #expect(!checked.out.contains("UndeclaredEffect") && !checked.out.contains("MissingEffectAnnotation"))
    }

    private struct CLIRun {
        var status: Int32
        var out: String
    }

    private func runAnnotate(_ binary: URL, _ args: [String], in dir: URL) throws -> CLIRun {
        let process = Process()
        process.executableURL = binary
        process.arguments = args
        process.currentDirectoryURL = dir
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return CLIRun(status: process.terminationStatus, out: (String(bytes: data, encoding: .utf8) ?? ""))
    }
}
