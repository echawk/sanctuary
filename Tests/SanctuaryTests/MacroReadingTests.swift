import Foundation
import Testing

@testable import SanctuaryCore

/// The code that macros write is read (design decision 29). Each role is tried with code that prints, which must be
/// caught, and with quiet code, which must not be reported.
@Suite(.enabled(if: MacroHarness.available)) struct MacroReadingTests {
    /// `CODE` in the source is a call that prints, or one that does not.
    private func check(_ source: String, _ name: String = "probe", line: Int = #line) throws {
        for (code, effects) in [("loud(1)", ["log"]), ("abs(1)", [])] {
            let text = source.replacingOccurrences(of: "CODE", with: code)
            let found = try MacroHarness.analyze(text).inferred(name)
            #expect(found == effects, "line \(line): \(code)")
        }
    }

    @Test func expressions() throws {
        try check("func probe() -> Int { #write(\"CODE\") }")
        try check("func probe() -> Int { let x = 2; return #write(\"CODE + x\") * 3 }")
        try check("func probe() -> [Int] { [1, 2].map { x in x + #write(\"CODE\") } }")
    }

    @Test func aMacroThatUsesAMacro() throws {
        try check("func probe() -> Int { #write(\"1 + #again(\\\"CODE\\\")\") }")
    }

    @Test func declarations() throws {
        try check(
            "enum E { #declare(\"static func made() -> Int { CODE }\") }\nfunc probe() -> Int { E.made() }")
        try check(
            "enum E { #declare(\"struct In { func made() -> Int { CODE } }\") }\n"
                + "func probe() -> Int { E.In().made() }")
    }

    @Test func bodies() throws {
        try check("@Body(\"{ CODE }\") func probe() -> Int { loud(2) }")
        try check("@Body(\"{ CODE }\")\nfunc probe() -> Int")
    }

    @Test func peers() throws {
        try check(
            "struct S { @Peer(\"func twin() -> Int { CODE }\") func own() -> Int { 1 } }\n"
                + "func probe(_ s: S) -> Int { s.twin() }")
        let own = try MacroHarness.analyze(
            "@Peer(\"func twin() -> Int { loud(1) }\") func own() -> Int { 1 }")
        #expect(own.inferred("own") == [])
    }

    @Test func accessors() throws {
        try check("struct S { @Accessor(\"get { CODE }\") var n: Int }\nfunc probe(_ s: S) -> Int { s.n }")
        try check(
            "struct S { var k = 0; @Accessor(\"get { k } set { k = newValue + CODE }\") var n: Int }\n"
                + "func probe(_ s: S) -> Int { var t = s; t.n = 2; return t.k }")
    }

    @Test func membersAndExtensions() throws {
        try check(
            "@Member(\"func more() -> Int { CODE }\") struct S { var n = 1 }\n"
                + "func probe(_ s: S) -> Int { s.more() + s.n }")
        try check(
            "@Extend(\"extension S: Greets { func greet() -> Int { CODE } }\") struct S { var n = 1 }\n"
                + "func probe(_ g: any Greets) -> Int { g.greet() }")
        try check(
            "@Member(\"init() { n = CODE }\") struct S { var n: Int }\nfunc probe() -> S { S() }")
    }

    @Test func attributesOnMembers() throws {
        try check(
            "@Mark(\"@Peer(\\\"func twin() -> Int { CODE }\\\")\") struct S { func own() -> Int { 1 } }\n"
                + "func probe(_ s: S) -> Int { s.twin() }")
    }

    @Test func severalRoles() throws {
        try check(
            "@Both(body: \"{ CODE }\", peer: \"func twin() -> Int { 1 }\") func probe() -> Int { 2 }")
    }

    @Test func aFunctionValueIsNotHidden() throws {
        let made = "struct S { let f: () -> Int }\nfunc make() -> S { S(f: { CODE }) }\n"
        try check(made + "func probe(_ s: S) -> Int { #write(\"s.f()\") }")
        try check(
            made
                + "func run(_ g: () -> Int) -> Int { g() }\nfunc probe(_ s: S) -> Int { #write(\"run(s.f)\") }"
        )
        let hidden = "func probe(_ x: Any) -> Int { #write(\"(x as! () -> Int)()\") }"
        #expect(try MacroHarness.analyze(hidden).inferred("probe").contains("unknown"))
    }

    // MARK: without the code, `.unknown`

    @Test func withoutSavedExpansions() throws {
        for (source, name) in [
            ("func probe() -> Int { #write(\"abs(1)\") }", "probe"),
            ("@Body(\"{ abs(1) }\") func probe() -> Int { 1 }", "probe"),
            (
                "struct S { @Accessor(\"get { abs(1) }\") var n: Int }\nfunc probe(_ s: S) -> Int { s.n }",
                "probe"
            ),
            (
                "@Member(\"func more() -> Int { abs(1) }\") struct S { var n = 1 }\n"
                    + "func probe(_ s: S) -> Int { s.more() }", "probe"
            ),
            (
                "@Extend(\"extension S: Greets { func greet() -> Int { abs(1) } }\") struct S {}\n"
                    + "func probe(_ s: any Greets) -> Int { s.greet() }", "probe"
            ),
        ] {
            #expect(
                try MacroHarness.analyze(source, saved: false).inferred(name).contains("unknown"), "\(source)"
            )
        }
    }

    /// The compiler saves code with a place in a function. The initial value of a stored property and a default
    /// argument have none.
    @Test func codeThatIsNotSaved() throws {
        for source in [
            "struct S { var n: Int = #write(\"CODE\") }\nfunc probe() -> S { S() }",
            "func probe(_ n: Int = #write(\"CODE\")) -> Int { n }",
        ] {
            for code in ["abs(1)", "loud(1)"] {
                let r = try MacroHarness.analyze(source.replacingOccurrences(of: "CODE", with: code))
                #expect(r.inferred("probe").contains("unknown"))
            }
        }
    }

    @Test func anExpansionThatIsNotAllOfIt() throws {
        // The file says less than what the compiler saw: the index has a call that the text lacks.
        let source = "func probe() -> Int { #write(\"loud(1) + abs(2)\") }"
        let r = try MacroHarness.analyze(source) { folder, _ in
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
                let url = folder.appendingPathComponent(name)
                let text = try String(contentsOf: url, encoding: .utf8)
                    .replacingOccurrences(of: "loud(1) + ", with: "")
                try text.write(to: url, atomically: true, encoding: .utf8)
            }
        }
        #expect(r.inferred("probe") == ["log", "unknown"])
    }

    @Test func anExpansionOfAnOlderText() throws {
        let source = "func probe() -> Int { #write(\"abs(1)\") }"
        let r = try MacroHarness.analyze(source) { _, file in
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: file.path)
        }
        #expect(r.inferred("probe").contains("unknown"))
    }

    @Test func anExpansionThatDoesNotParse() throws {
        let source = "func probe() -> Int { #write(\"abs(1)\") }\nfunc other() -> Int { 1 }"
        let r = try MacroHarness.analyze(source) { folder, _ in
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
                let url = folder.appendingPathComponent(name)
                let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(
                    of: "abs(", with: "abs((")
                try text.write(to: url, atomically: true, encoding: .utf8)
            }
        }
        #expect(r.inferred("probe").contains("unknown"))
        #expect(r.inferred("other") == [])
        #expect(r.report.parseErrors.isEmpty)
    }

    @Test func byNameWithoutAnIndex() throws {
        #expect(
            try MacroHarness.analyze("func probe() -> Int { #write(\"loud(1)\") }", indexed: false)
                .inferred("probe") == ["log"])
        #expect(
            try MacroHarness.analyze("func probe() -> Int { #write(\"abs(1)\") }", indexed: false)
                .inferred("probe") == [])
        #expect(
            try MacroHarness.analyze("@Body(\"{ abs(1) }\") func probe() -> Int { 1 }", indexed: false)
                .inferred("probe") == [])
    }

    // MARK: places

    @Test func reportsSpeakOfTheFile() throws {
        let source = #"""
            @Member("func more() -> Int {\n\n\n print(1); return 1 }")
            struct S { var n = 1 }
            func probe(_ s: S) -> Int {
                #write("abs(\n1\n)") +
                    s.more()
            }
            func after() -> Int { print(3); return 3 }
            """#
        var config = Config()
        config.defaultPure = ["**"]
        config.requireAnnotations = ["**"]
        let r = try MacroHarness.analyze(source, config: config)
        #expect(r.line("probe") == 3)
        #expect(r.line("after") == 7)
        #expect(r.line("more") == 2)
        #expect(r.report.diagnostics.contains { $0.loc.line == 2 && $0.message.contains("more") })
        #expect(r.report.diagnostics.contains { $0.loc.line == 7 })
        let why = r.provenance.why(function: "after").flatMap {
            $0.lines(effect: "log", showContained: false)
        }
        #expect(why.joined().contains("Snippet.swift:7"))
        // What a macro wrote has no place for an annotation.
        #expect(!r.sites.contains { $0.name.contains("more") })
    }

    @Test func namesOfExpansionFiles() {
        func read(_ name: String, _ range: String) -> MacroExpansion? {
            MacroExpansion(
                path: "/t/" + name, contents: "x\n// original-source-range: " + range + "\n", written: Date())
        }
        let e = read(
            "@__swiftmacro_1B0012Bswift_DrJCafMX18_27_5callsfMf_.swift", "/a b:c/B-1.swift:19:28-20:42")
        #expect(e?.name == "calls" && e?.kind == .freestanding && e?.number == 0)
        #expect(
            e?.file == "/a b:c/B-1.swift" && e?.start.line == 19 && e?.end.line == 20 && e?.end.column == 42)
        let m = read("@__swiftmacro_1A1S4AddsfMm3_.swift", "/A.swift:1:2-1:2")
        #expect(m?.name == "Adds" && m?.kind == .member && m?.number == 4)
        #expect(read("@__swiftmacro_1A1S4AddsfMm_.swift", "nowhere") == nil)
        #expect(read("other.swift", "/A.swift:1:2-1:2") == nil)
    }
}
