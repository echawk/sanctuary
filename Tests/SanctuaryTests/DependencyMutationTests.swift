import Foundation
import Testing

@testable import SanctuaryCore

/// Mutation: an effect inserted into a dependency's function must reach the project's `@Pure` callers. The
/// fixture has ten functions that are pure as written, each called directly and through a second function.
@Suite(.enabled(if: DependencyBuild.available)) struct DependencyMutationTests {
    /// The statement that performs each effect, and the effect it must be reported as.
    static let mutations: [(statement: String, effect: String)] = [
        ("_ = Date()", "clock"),
        ("_ = Int.random(in: 0..<2)", "random"),
        ("print(\"m\")", "log"),
        ("_ = ProcessInfo.processInfo.environment", "env"),
        ("_ = FileManager.default.currentDirectoryPath", "fs"),
        ("mutantCounter += 1", "mutableGlobal"),
        ("var v = 0; withUnsafePointer(to: &v) { _ in }", "unsafe"),
        ("_ = fixture_tick()", "unknown"),
        ("_ = socket(AF_INET, SOCK_STREAM, 0)", "net"),
        ("var b: UInt8 = 0; _ = read(0, &b, 1)", "io"),
    ]

    private static func edit(_ path: String, _ text: String) -> String {
        guard path.hasSuffix("Mutants.swift") else { return text }
        var out = text
        for (i, m) in mutations.enumerated() {
            out = out.replacingOccurrences(of: "// MUTATE \(i)", with: m.statement)
        }
        return out
    }

    static let clean = Result { try DependencyBuild.make() }
    static let mutated = Result { try DependencyBuild.make(edit: edit) }

    private func violations(_ r: Report, _ name: String) -> [String] {
        (r.functions.first { $0.package == nil && $0.name.hasPrefix(name + "(") }?.violations.map(\.effect)
            ?? [
                "<missing>"
            ]).sorted()
    }

    @Test func theUnmutatedDependencyFlagsNothing() throws {
        let r = try Self.clean.get().analyze(.all)
        for i in Self.mutations.indices {
            #expect(violations(r, "mutantDirect\(i)") == [], "mutantDirect\(i)")
            #expect(violations(r, "mutantVia\(i)") == [], "mutantVia\(i)")
        }
    }

    @Test func everyInsertedEffectReachesItsCallers() throws {
        let r = try Self.mutated.get().analyze(.all)
        var missed = 0
        for (i, m) in Self.mutations.enumerated() {
            for caller in ["mutantDirect\(i)", "mutantVia\(i)"] where violations(r, caller) != [m.effect] {
                missed += 1
                Issue.record("\(caller): expected [\(m.effect)], got \(violations(r, caller))")
            }
        }
        #expect(missed == 0)
    }

    @Test func anEffectInsideAnAnnotatedDependencyFunctionIsItsContract() throws {
        // `declaredPure` is `@Pure`; the mutant makes its body read the clock, which the contract does not allow.
        let build = try DependencyBuild.make { path, text in
            path.hasSuffix("Dep.swift")
                ? text.replacingOccurrences(of: "// MUTATE annotated", with: "_ = Date()") : text
        }
        let r = try build.analyze(.all)
        #expect(violations(r, "pureCallsDeclaredPure") == [])
        let f = r.functions.first { $0.package == "FixtureDep" && $0.name.hasPrefix("declaredPure(") }
        #expect(f?.violations.isEmpty == true && f?.inferred == ["clock"] && f?.declared == [])
    }
}
