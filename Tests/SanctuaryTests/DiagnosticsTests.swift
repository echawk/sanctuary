import Foundation
import SanctuaryCore
import Testing

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(
    "Fixtures")

private func analyze(_ text: String, path: String = "Sources/A.swift", config: Config = Config()) -> Report {
    Analyzer.analyze([SourceInput(path: path, text: text)], config: config)
}

private func group(_ r: Report, _ g: DiagnosticGroup) -> [Diagnostic] {
    r.diagnostics.filter { $0.group == g }
}

/// An error (UndeclaredEffect) and a warning (MissingEffectAnnotation).
private func mixedReport() -> Report {
    analyze(
        """
        @Pure
        func bad() -> Double { Date().timeIntervalSince1970 }
        func loose() -> Int { 1 }
        """, config: Config(requireAnnotations: ["Sources/**"]))
}

/// The severities of `r`'s diagnostics after the flags are applied.
private func severities(
    _ r: Report, _ flags: [String], config: Config = Config()
) throws -> [Diagnostic.Severity] {
    let opts = try DiagnosticOptions.make(config: config, flags: flags)
    return DiagnosticOptions.apply(opts, to: r.diagnostics).map(\.severity)
}

@Suite struct DiagnosticsTests {
    @Test func undeclaredEffectRendersWithPath() throws {
        let url = fixtures.appendingPathComponent("Transitive.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        let r = Analyzer.analyze([SourceInput(path: "Fixtures/Transitive.swift", text: text)])
        let d = try #require(r.diagnostics.first)
        let at = "Fixtures/Transitive.swift:7:26"
        let head = "\(at): error: call to 'middle()' performs effect '.clock',"
        let tail = " but 'outer()' is declared @Pure [#UndeclaredEffect]"
        let note = "\(at): note: effect path: outer() -> middle() -> inner() -> Date()"
        #expect(d.rendered == head + tail + "\n" + note)
    }

    @Test func unknownCalleeWordingAndNotes() throws {
        let r = analyze("@Pure\nfunc callsUnknown() { mystery(1) }\n")
        let d = try #require(group(r, .unknownCallee).first)
        #expect(d.severity == .error)
        #expect(
            d.message == "call to unknown function 'mystery(_:)' is assumed to perform '.unknown', but "
                + "'callsUnknown()' is declared @Pure")
        #expect(
            d.notes.map(\.message) == [
                "effect path: callsUnknown() -> mystery(_:)",
                "add 'mystery(_:)' to the catalog in .sanctuary.yml if it has no effects",
            ])
        #expect(d.rendered.contains(" [#UnknownCallee]\n"))
        #expect(group(r, .undeclaredEffect).isEmpty)
    }

    @Test func unknownEffectAndInvalidAnnotationGroups() throws {
        let r = analyze("@Effects(.dbb)\nfunc f() {}\n@Effects(dbb)\nfunc g() {}\n")
        let unknown = try #require(group(r, .invalidEffectName).first)
        #expect(unknown.message == "unknown effect '.dbb' on 'f()'")
        #expect(unknown.notes.map(\.message) == ["declare it with Effect(\"dbb\") or in .sanctuary.yml"])
        let invalid = try #require(group(r, .invalidAnnotation).first)
        #expect(invalid.severity == .error)
        let expected = "unsupported @Effects argument 'dbb'; use a leading-dot effect such as .db"
        #expect(invalid.message == expected)
    }

    @Test func missingAnnotationForFunctionsInitsAndProperties() throws {
        let source = """
            import Foundation
            func plain() -> Int { 1 }
            func clocked() -> Double { Date().timeIntervalSince1970 }
            struct S {
                init() {}
                var stamp: Double { Date().timeIntervalSince1970 }
                subscript(i: Int) -> Int { i }
                var stored: Int = 0
            }
            @Pure func annotated() -> Int { 1 }
            func holder() -> Int {
                func local() -> Int { 2 }
                return local()
            }
            let closure = { 1 }
            """
        let config = Config(requireAnnotations: ["Sources/**"])
        let r = analyze(source, path: "Sources/Domain/A.swift", config: config)
        let warnings = group(r, .missingEffectAnnotation)
        let fixes = ["@Pure", "@Effects(.clock)", "@Pure", "@Effects(.clock)", "@Pure", "@Pure"]
        #expect(
            warnings.map(\.fixIt) == fixes
        )
        #expect(warnings.allSatisfy { $0.severity == .warning })
        #expect(warnings[0].message == "'plain()' has no effect annotation")
        #expect(warnings[0].notes.map(\.message) == ["inferred effects: none", "insert '@Pure'"])
        let clockNotes = ["inferred effects: .clock", "insert '@Effects(.clock)'"]
        #expect(warnings[1].notes.map(\.message) == clockNotes)
        // A computed property is one declaration: one warning, on the property.
        #expect(warnings[3].message.hasPrefix("'S.stamp"))
        #expect(warnings[3].loc.line == 6)
        #expect(!warnings.contains { $0.message.contains("local") || $0.message.contains("closure") })
        #expect(!warnings.contains { $0.message.contains("stored") || $0.message.contains("annotated") })
    }

    @Test func annotatedInheritedAndDefaultPureAreNotWarned() {
        let source = """
            protocol Clocky {
                @Effects(.clock) func now() -> Int
            }
            struct Impl: Clocky {
                func now() -> Int { 0 }
            }
            struct Property {
                @Effects(.clock) var t: Double { Date().timeIntervalSince1970 }
            }
            func inDomain() -> Int { 1 }
            """
        let config = Config(defaultPure: ["Sources/Domain/**"], requireAnnotations: ["Sources/**"])
        let inDomain = analyze(source, path: "Sources/Domain/A.swift", config: config)
        #expect(group(inDomain, .missingEffectAnnotation).isEmpty)
        let elsewhere = analyze(source, path: "Sources/Other/A.swift", config: config)
        let messages = group(elsewhere, .missingEffectAnnotation).map(\.message)
        #expect(messages == ["'inDomain()' has no effect annotation"])
    }

    @Test func severityFlagsMapLikeSwiftc() throws {
        let r = mixedReport()
        #expect(try severities(r, []) == [.error, .warning])
        #expect(try severities(r, ["-Werror", "MissingEffectAnnotation"]) == [.error, .error])
        let asErrors = ["-warnings-as-errors", "-Wwarning", "MissingEffectAnnotation"]
        #expect(try severities(r, asErrors) == [.error, .warning])
        let lastWins = ["-Wwarning", "MissingEffectAnnotation", "-warnings-as-errors"]
        #expect(try severities(r, lastWins) == [.error, .error])
        #expect(try severities(r, ["-suppress-warnings"]) == [.error])
    }

    @Test func severityFlagUsageErrors() {
        let conflict = "error: conflicting options '-suppress-warnings' and '-warnings-as-errors'"
        #expect(throws: DiagnosticOptions.UsageError(description: conflict)) {
            let flags = ["-suppress-warnings", "-warnings-as-errors"]
            _ = try DiagnosticOptions.make(config: Config(), flags: flags)
        }
        #expect(throws: DiagnosticOptions.UsageError.self) {
            _ = try DiagnosticOptions.make(config: Config(), flags: ["-Werror", "Nope"])
        }
        #expect(throws: DiagnosticOptions.UsageError.self) {
            _ = try DiagnosticOptions.make(config: Config(), flags: ["-Wwarning", "UndeclaredEffect"])
        }
        #expect(throws: DiagnosticOptions.UsageError.self) {
            let flags = ["-Werror", "MissingEffectAnnotation", "-suppress-warnings"]
            _ = try DiagnosticOptions.make(config: Config(), flags: flags)
        }
    }

    @Test func configWerrorIsOverriddenByCommandLine() throws {
        let config = Config(werror: ["MissingEffectAnnotation"])
        let cli = try DiagnosticOptions.make(config: config, flags: ["-Wwarning", "MissingEffectAnnotation"])
        #expect(cli.severity(of: .missingEffectAnnotation) == .warning)
        let none = try DiagnosticOptions.make(config: config, flags: [])
        #expect(none.severity(of: .missingEffectAnnotation) == .error)
    }

    @Test func exitStatusFollowsErrorsOnly() throws {
        let r = mixedReport()
        // Exit 1 is decided by error-severity diagnostics left after mapping.
        let warningsOnly = group(r, .missingEffectAnnotation)
        let options = try DiagnosticOptions.make(config: Config(), flags: [])
        let plain = DiagnosticOptions.apply(options, to: warningsOnly)
        #expect(!plain.contains { $0.severity == .error })
        let werrored = DiagnosticOptions.apply(
            try DiagnosticOptions.make(config: Config(), flags: ["-Werror", "MissingEffectAnnotation"]),
            to: warningsOnly)
        #expect(werrored.contains { $0.severity == .error })
    }

    @Test func jsonRoundTripKeepsGroupNotesAndFixIt() throws {
        let d = try #require(group(mixedReport(), .missingEffectAnnotation).first)
        let data = try JSONEncoder().encode(d)
        let json = String(bytes: data, encoding: .utf8) ?? ""
        #expect(json.contains("\"group\""))
        #expect(json.contains("\"notes\""))
        #expect(json.contains("\"fixIt\""))
        #expect(try JSONDecoder().decode(Diagnostic.self, from: data) == d)
    }

    @Test func printDiagnosticGroupsListsEveryGroup() {
        let lines = DiagnosticGroup.listing()
        #expect(lines.count == DiagnosticGroup.allCases.count)
        for g in DiagnosticGroup.allCases {
            #expect(lines.contains { $0.hasPrefix(g.rawValue) && $0.contains(g.defaultSeverity.rawValue) })
        }
    }
}
