import Foundation
import Testing

@testable import SanctuaryCore

/// `assume:` entries for the symbols whose source the analysis has: dependency functions, stored closures
/// and protocol requirements, plus the report of entries that matched nothing. The fixture is `DepProject`.
@Suite(.enabled(if: DependencyBuild.available)) struct AssumeTests {
    static let build = Result { try DependencyBuild.make() }

    private func report(_ entries: [(String, [String])]) throws -> Report {
        let config = Config(
            assume: entries.map { .init(symbol: $0.0, effects: $0.1, reason: "vouched for in a test") })
        return try Self.build.get().analyze(.all, config: config)
    }

    private func function(_ r: Report, _ name: String) -> FunctionReport? {
        r.functions.first { $0.package == nil && $0.name.hasPrefix(name + "(") }
    }

    private func violated(_ r: Report, _ name: String) -> [String] {
        (function(r, name)?.violations.map(\.effect) ?? ["<missing>"]).sorted()
    }

    private func unused(_ r: Report) -> [String] {
        r.trust.assumptions.filter { $0.kind == "assume" && $0.unused }.map(\.symbolOrFunction).sorted()
    }

    @Test func withoutEntriesTheFourKindsAreUnknownOrEffectful() throws {
        let r = try report([])
        #expect(violated(r, "pureDepEffectful") == ["clock"])
        #expect(violated(r, "pureGrows") == ["unknown"])
        #expect(violated(r, "pureGlobalHook") == ["mutableGlobal", "unknown"])
        #expect(violated(r, "pureMakes") == ["mutableGlobal", "unknown"])
        #expect(violated(r, "pureInactiveBytes") == ["unknown"])
    }

    // MARK: a dependency function

    @Test func aDependencyFunctionIsReplacedByItsEntry() throws {
        for spelling in ["FixtureDep.depEffectful", "depEffectful", "FixtureDep.depEffectful()"] {
            let r = try report([(spelling, [])])
            #expect(violated(r, "pureDepEffectful") == [], "\(spelling)")
            #expect(unused(r) == [], "\(spelling) is used")
        }
        // The entry's effects replace the inferred ones, and the diagnostic names the entry.
        let r = try report([("FixtureDep.depEffectful", ["net"])])
        #expect(violated(r, "pureDepEffectful") == ["net"])
        let note = r.diagnostics.flatMap(\.notes).first {
            $0.message.contains("via assumption 'FixtureDep.depEffectful'")
        }
        #expect(note?.message.contains("vouched for in a test") == true)
        #expect(
            r.trust.assumptions.contains {
                $0.kind == "assume" && $0.symbolOrFunction == "FixtureDep.depEffectful"
            })
    }

    @Test func aTypoIsReportedAsUnused() throws {
        let r = try report([("FixtureDep.depEffectfull", []), ("FixtureDep.depEffectful", [])])
        #expect(unused(r) == ["FixtureDep.depEffectfull"])
        #expect(violated(r, "pureDepEffectful") == [])
    }

    // MARK: stored closures, keyed by the property

    @Test func aStoredClosurePropertyIsKeyedByTheProperty() throws {
        let r = try report([("Allocator.reallocate", [])])
        #expect(violated(r, "pureGrows") == [])
        #expect(unused(r) == [])
        let qualified = try report([("FixtureDep.Allocator.reallocate", [])])
        #expect(violated(qualified, "pureGrows") == [])
        let wrong = try report([("Allocator.realloc", [])])
        #expect(violated(wrong, "pureGrows") == ["unknown"])
        #expect(unused(wrong) == ["Allocator.realloc"])
    }

    @Test func aGlobalAndAStaticClosureAreKeyedByTheirNames() throws {
        let r = try report([("globalHook", []), ("Registry.factory", ["log"])])
        #expect(violated(r, "pureGlobalHook") == ["mutableGlobal"])
        #expect(violated(r, "pureMakes") == ["log", "mutableGlobal"])
        #expect(unused(r) == [])
        let note = r.diagnostics.flatMap(\.notes).first {
            $0.message.contains("via assumption 'Registry.factory'")
        }
        #expect(note != nil)
    }

    // MARK: protocol requirements

    @Test func aRequirementEntryIsTheBoundAndConformancesAreChecked() throws {
        let r = try report([("FixtureDep.Record.loadRecord", [])])
        // Callers see exactly the entry's effects, not the conformance's.
        #expect(violated(r, "pureUsesRecord") == [])
        // The project conformance reads the clock: it breaks the bound.
        #expect(violated(r, "DiskRecord.loadRecord") == ["clock"])
        let v = function(r, "DiskRecord.loadRecord")?.violations.first
        #expect(
            v?.message.contains("required by assumed 'FixtureDep.Record.loadRecord'") == true,
            "\(v?.message ?? "")")
        #expect(unused(r) == [])
    }

    @Test func aStdlibRequirementEntryBoundsItsProjectConformances() throws {
        // Without the entry the conformance's clock reaches a generic caller; with it the caller sees the bound.
        let none = try report([])
        #expect(violated(none, "pureSumsAny") == ["clock", "unsafe"])
        let r = try report([("Sequence.withContiguousStorageIfAvailable", [])])
        #expect(violated(r, "pureSumsAny") == [])
        #expect(violated(r, "pureActiveBytes") == [])
        #expect(violated(r, "ClockSequence.withContiguousStorageIfAvailable") == ["clock"])
        #expect(unused(r) == [])
    }

    @Test func aCallReadByNameNeedsTheMemberSpelling() throws {
        // The call sits in a `#if` branch the build did not compile: it is read by name, and the receiver's type is
        // unknown, so only the member overlay `.name` can match.
        let qualified = try report([("Sequence.withContiguousStorageIfAvailable", [])])
        #expect(violated(qualified, "pureInactiveBytes") == ["unknown"])
        let member = try report([(".withContiguousStorageIfAvailable", [])])
        #expect(violated(member, "pureInactiveBytes") == [])
        #expect(unused(member) == [])
    }
}
