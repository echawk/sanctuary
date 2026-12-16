import Foundation
import SanctuaryCore
import Testing

/// Decision 16: a call through an unannotated requirement of a public protocol is `.unknown` and warned about;
/// through an internal one it is the union of the known conformances; an annotation bounds either.
@Suite struct ProtocolDispatchTests {
    private func reports(_ source: String, indexOnly: Bool = false, syntacticOnly: Bool = false) throws -> [(
        mode: String, report: Report
    )] {
        var out: [(mode: String, report: Report)] = []
        if !indexOnly {
            out.append(("syntactic", Analyzer.analyze([SourceInput(path: "P.swift", text: source)])))
        }
        if IndexHarness.available, !syntacticOnly { out.append(("index", try IndexHarness.analyze(source))) }
        return out
    }

    private func inferred(_ r: Report, _ name: String) -> [String]? {
        r.functions.first { $0.name == name }?.inferred
    }

    private func warnings(_ r: Report) -> [Diagnostic] { r.diagnostics.filter { $0.severity == .warning } }

    private static let conformances = """
        struct Idle: Worker { func work() {} }
        struct Quiet: Worker { func work() {} }
        """

    @Test func publicUnannotatedProtocolWithPureConformancesIsStillIoAndWarned() throws {
        for visibility in ["public"] {
            let source = """
                \(visibility) protocol Worker { func work() }
                \(Self.conformances)
                func probe(_ w: Worker) { w.work() }
                """
            for (mode, r) in try reports(source) {
                #expect(inferred(r, "probe(_:)") == ["unknown"], "\(mode)")
                let w = try #require(warnings(r).first, "\(mode)")
                #expect(warnings(r).count == 1, "\(mode)")
                #expect(w.loc.line == 4, "\(mode): the call site")
                #expect(
                    w.message.hasPrefix(
                        "call to 'Worker.work()' dispatches through unannotated requirement of public protocol "
                            + "'Worker'; assuming '.unknown'"), "\(mode): \(w.message)")
                let hint = "annotate the requirement with @Pure or @Effects(...)"
                #expect(w.notes.contains { $0.message == hint }, "\(mode)")
                #expect(w.group == .unannotatedProtocolRequirement, "\(mode)")
                #expect(w.rendered.contains(": warning: call to"), "\(mode)")
                #expect(r.diagnostics.allSatisfy { $0.severity == .warning }, "a warning is not an error")
            }
        }
    }

    @Test func packageProtocolsCountAsPublic() throws {
        let source = """
            package protocol Worker { func work() }
            \(Self.conformances)
            func probe(_ w: Worker) { w.work() }
            """
        // swiftc needs -package-name for `package`, so only the syntactic mode runs here.
        for (mode, r) in try reports(source, syntacticOnly: true) {
            #expect(inferred(r, "probe(_:)") == ["unknown"], "\(mode)")
            #expect(warnings(r).count == 1, "\(mode)")
        }
    }

    @Test func publicDispatchKeepsConformanceEffectsThatIoDoesNotCover() throws {
        let source = """
            public protocol Worker { func work() }
            struct Noisy: Worker { func work() { _ = Date() } }
            func probe(_ w: Worker) { w.work() }
            """
        for (mode, r) in try reports(source) {
            #expect(inferred(r, "probe(_:)") == ["clock", "unknown"], "\(mode)")
        }
    }

    @Test func internalProtocolUsesTheUnionOfItsConformances() throws {
        for visibility in ["", "fileprivate ", "private "] {
            let pure = """
                \(visibility)protocol Worker { func work() }
                \(Self.conformances)
                \(visibility.isEmpty ? "" : "fileprivate ")func probe(_ w: Worker) { w.work() }
                """
            let mixed = pure + "\nstruct Noisy: Worker { func work() { print(1) } }"
            for (mode, r) in try reports(pure) {
                #expect(inferred(r, "probe(_:)") == [], "\(mode) \(visibility)")
                #expect(warnings(r).isEmpty, "\(mode) \(visibility)")
            }
            for (mode, r) in try reports(mixed) {
                #expect(inferred(r, "probe(_:)") == ["log"], "\(mode) \(visibility)")
                #expect(warnings(r).isEmpty, "\(mode) \(visibility)")
            }
        }
    }

    @Test func internalProtocolWithoutConformancesFallsBackToIoWithoutAWarning() throws {
        let source = """
            protocol Lonely { func call() }
            struct Unrelated { func call() {} }
            func probe(_ l: Lonely) { l.call() }
            """
        for (mode, r) in try reports(source) {
            #expect(inferred(r, "probe(_:)") == ["unknown"], "\(mode)")
            #expect(warnings(r).isEmpty, "\(mode)")
        }
    }

    @Test func annotatedPublicRequirementIsTheBoundAndIsNotWarned() throws {
        let source = """
            public protocol Worker { @Pure func work() }
            struct Idle: Worker { func work() {} }
            struct Bad: Worker { func work() { print(1) } }
            @Pure func probe(_ w: Worker) { w.work() }
            """
        for (mode, r) in try reports(source) {
            #expect(inferred(r, "probe(_:)") == [], "\(mode)")
            #expect(warnings(r).isEmpty, "\(mode)")
            #expect(
                r.functions.first { $0.name == "Bad.work()" }?.violations.map(\.effect) == ["log"], "\(mode)")
        }
    }

    @Test func callOnAConcreteTypeUsesThatImplementationOnlyAndIsNotWarned() throws {
        let source = """
            public protocol Worker { func work() }
            struct Idle: Worker { func work() {} }
            struct Noisy: Worker { func work() { print(1) } }
            func probe() { Idle().work() }
            func viaProtocol(_ w: Worker) { w.work() }
            """
        for (mode, r) in try reports(source, indexOnly: true) {
            #expect(inferred(r, "probe()") == [], "\(mode)")
            #expect(inferred(r, "viaProtocol(_:)") == ["log", "unknown"], "\(mode)")
            #expect(warnings(r).count == 1, "\(mode): only the call through the protocol")
        }
    }

    @Test func staticCallOnAConcreteTypeIsNotThroughTheProtocol() throws {
        // Syntactically a type-qualified call is the one place a concrete receiver is identifiable.
        let source = """
            public protocol Maker { static func make() -> Int }
            struct Idle: Maker { static func make() -> Int { 1 } }
            struct Noisy: Maker { static func make() -> Int { print(1); return 2 } }
            func probe() -> Int { Idle.make() }
            """
        for (mode, r) in try reports(source) {
            #expect(inferred(r, "probe()") == [], "\(mode)")
            #expect(warnings(r).isEmpty, "\(mode)")
        }
    }

    @Test func protocolExtensionDefaultsOfAPublicProtocolAreStillIo() throws {
        let source = """
            public protocol Greeter { func greet() }
            extension Greeter { func greet() {} }
            struct Plain: Greeter {}
            func viaProtocol(_ g: Greeter) { g.greet() }
            """
        for (mode, r) in try reports(source) {
            #expect(inferred(r, "viaProtocol(_:)") == ["unknown"], "\(mode)")
            #expect(warnings(r).count == 1, "\(mode)")
        }
    }
}
