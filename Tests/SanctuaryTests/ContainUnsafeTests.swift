import Foundation
import Testing

@testable import SanctuaryCore

/// `contain_unsafe: dependencies` (decision 20): the fixture dependency has a safe function that wraps
/// `withUnsafeBytes` (`byteSum`), and the app has a function that calls `withUnsafeBytes` itself.
@Suite(.enabled(if: DependencyBuild.available)) struct ContainUnsafeTests {
    private static let on = Config(containUnsafe: .dependencies)

    private func report(_ config: Config) throws -> Report {
        try DependencyTests.build.get().analyze(.all, config: config)
    }

    private func violated(_ r: Report, _ name: String) -> [String] {
        (r.functions.first { $0.package == nil && $0.name.hasPrefix(name + "(") }?.violations.map(\.effect)
            ?? ["<missing>"]).sorted()
    }

    private func inferred(_ r: Report, _ name: String, package: String? = nil) -> [String] {
        r.functions.first { $0.package == package && $0.name.hasPrefix(name + "(") }?.inferred
            ?? ["<missing>"]
    }

    @Test func aSafeWrapperIsUnsafeToItsCallersByDefault() throws {
        let r = try report(Config())
        #expect(violated(r, "pureWrapsSafe") == ["unsafe"])
        #expect(violated(r, "pureWrapsSafeViaMiddle") == ["unsafe"])
        #expect(inferred(r, "unannotatedWrapsSafe") == ["unsafe"])
    }

    @Test func aSafeWrapperIsPureToItsCallersWithTheOptionOn() throws {
        let r = try report(Self.on)
        #expect(violated(r, "pureWrapsSafe") == [])
        #expect(violated(r, "pureWrapsSafeViaMiddle") == [])
        #expect(inferred(r, "unannotatedWrapsSafe") == [])
        // Inside its package the wrapper still has the effect.
        #expect(inferred(r, "byteSum", package: "FixtureDep") == ["unsafe"])
        #expect(inferred(r, "byteSumMiddle", package: "FixtureDep") == ["unsafe"])
    }

    @Test func unsafeInTheProjectsOwnCodeIsStillUnsafe() throws {
        for config in [Config(), Self.on] {
            let r = try report(config)
            #expect(violated(r, "pureOwnUnsafe") == ["unsafe"], "contain_unsafe \(config.containUnsafe)")
        }
    }

    @Test func otherEffectsStillPassThroughTheWrapper() throws {
        for config in [Config(), Self.on] {
            let r = try report(config)
            let expected = config.containUnsafe == .none ? ["clock", "unsafe"] : ["clock"]
            #expect(
                violated(r, "pureWrapsSafeAndClock") == expected, "contain_unsafe \(config.containUnsafe)")
        }
    }

    @Test func unknownIsNotContained() throws {
        // `pureCallsC` reaches `.unknown` through the dependency; the option must not touch it.
        let r = try report(Self.on)
        #expect(violated(r, "pureCallsC") == ["unknown"])
    }

    @Test func theConfigKeyParses() throws {
        #expect(try Config.parse(yaml: "contain_unsafe: dependencies").containUnsafe == .dependencies)
        #expect(try Config.parse(yaml: "contain_unsafe: none").containUnsafe == .none)
        #expect(try Config.parse(yaml: "ignore: []").containUnsafe == .none)
        #expect(throws: Config.ConfigError.self) { try Config.parse(yaml: "contain_unsafe: sometimes") }
    }

    @Test func theHiddenOriginIsFoundThroughProjectCallersToo() throws {
        let p = try DependencyTests.build.get().analyzeFull(.all, config: Self.on).provenance
        let f = try #require(p.why(function: "unannotatedOuter").first)
        #expect(f.effects.allSatisfy { !($0.has) }, "nothing is inferred")
        let c = try #require(f.contained.first)
        #expect(c.hops.count == 3, "outer -> wrapper -> byteSum -> withUnsafeBytes")
        #expect(c.hops.contains { $0.text.contains("contained here") })
        #expect(c.hops.last?.text.contains("withUnsafeBytes") == true)
    }

    @Test func whyStillShowsTheContainedOrigin() throws {
        let b = try DependencyTests.build.get()
        let p = try b.analyzeFull(.all, config: Self.on).provenance
        let f = try #require(p.why(function: "pureWrapsSafe").first)
        let asked = f.lines(effect: "unsafe", showContained: false)
        #expect(asked.first?.contains("does not have .unsafe") == true)
        #expect(asked.contains { $0.contains("[contained]") && $0.contains("byteSum") })
        let full = f.lines(effect: "unsafe", showContained: true).joined(separator: "\n")
        #expect(full.contains("withUnsafeBytes"), "the chain below the contained edge is shown")
        // Off: nothing is contained, the effect is plain.
        let off = try b.analyzeFull(.all).provenance
        let g = try #require(off.why(function: "pureWrapsSafe").first)
        #expect(g.contained.isEmpty)
        #expect(g.lines(effect: "unsafe", showContained: false).first?.contains("has .unsafe") == true)
    }
}
