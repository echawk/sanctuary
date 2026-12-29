import Foundation
import SwiftSyntax
import Testing

@testable import SanctuaryCore

/// Code the analysis was not written for is `.unknown`, never pure by omission (design decision 24).
@Suite struct LanguageSupportTests {
    /// Every kind of declaration, statement, expression and pattern the parser can produce has a treatment. The
    /// kinds come from the parser library itself, so an update that adds one fails here until it is modelled.
    @Test func everyKindOfSyntaxHasATreatment() {
        var missing: [String] = []
        for structure in [
            ExprSyntax.structure, StmtSyntax.structure, DeclSyntax.structure, PatternSyntax.structure,
        ] {
            guard case .choices(let choices) = structure else { continue }
            for case .node(let node) in choices where !Self.notCode.contains("\(node)") {
                guard let kind = Self.kinds["\(node)"] else {
                    missing.append("\(node)")
                    continue
                }
                if LanguageSupport.treatment(of: kind) == nil { missing.append("\(node)") }
            }
        }
        #expect(missing.isEmpty, "\(missing.sorted())")
    }

    /// Placeholders the parser inserts for code that does not parse, and nodes behind an experimental feature flag:
    /// they stay `.unknown`. The `canImport` pair only occurs in the condition of an `#if`.
    private static let notCode: Set<String> = [
        "MissingExprSyntax", "MissingStmtSyntax", "MissingDeclSyntax", "MissingPatternSyntax",
        "EditorPlaceholderExprSyntax", "EditorPlaceholderDeclSyntax", "UnexpectedCodeDeclSyntax",
        "DoExprSyntax",
        "ThenStmtSyntax", "UsingDeclSyntax", "_CanImportExprSyntax", "_CanImportVersionInfoSyntax",
    ]

    private static let kinds: [String: SyntaxKind] = Dictionary(
        uniqueKeysWithValues: LanguageSupport.allKinds.map { ("\($0.syntaxNodeType)", $0) })

    private func inferred(_ source: String, _ name: String) -> [String]? {
        let r = Analyzer.analyze([SourceInput(path: "A.swift", text: source)])
        return r.functions.first { $0.name.hasPrefix(name + "(") }?.inferred
    }

    @Test func aMacroWithoutSourceIsUnknown() {
        #expect(inferred("func f() -> Int { #mystery(1) }", "f") == ["unknown"])
        #expect(inferred("@Rewritten func f() -> Int { 1 }", "f") == ["unknown"])
        #expect(
            inferred("@Generated struct S { var n = 1 }\nfunc f(_ s: S) -> Int { s.n }", "f") == ["unknown"])
        #expect(inferred("func f() -> String { #function }", "f") == [])
        #expect(inferred("@discardableResult @inlinable func f() -> Int { 1 }", "f") == [])
    }

    @Test func anOperatorWithoutSourceIsUnknown() {
        #expect(inferred("func f(_ a: Int, _ b: Int) -> Int { a <~> b }", "f") == ["unknown"])
        #expect(inferred("func f(_ a: Int) -> Int { √a }", "f") == ["unknown"])
        #expect(inferred("func f(_ a: Int, _ b: Bool) -> Int { !b ? -a : ~a << 2 }", "f") == [])
    }

    @Test func aResultBuilderWithoutSourceIsUnknown() {
        #expect(inferred("@HTMLBuilder func page() -> Int { 1 }", "page") == ["unknown"])
        #expect(inferred("func page(@HTMLBuilder _ f: () -> Int) -> Int { f() }", "page") == ["unknown"])
        #expect(inferred("func page(@ViewBuilder _ f: () -> Int) -> Int { f() }", "page") == [])
    }

    @Test func aCatalogEntryVouchesForAMacro() throws {
        let config = try Config.parse(
            yaml:
                """
                catalog:
                  - symbol: "#mystery"
                    effects: [clock]
                    reason: stamps the build time
                  - symbol: "@Rewritten"
                    effects: []
                    reason: only adds an availability check
                """)
        let source = "@Rewritten func f() -> Int { #mystery }"
        let r = Analyzer.analyze([SourceInput(path: "A.swift", text: source)], config: config)
        #expect(r.functions.first?.inferred == ["clock"])
    }

    @Test func anUnknownMemberIsUnknown() {
        #expect(inferred("func f(_ x: Mystery) -> Int { x.somethingElse }", "f") == ["unknown"])
        #expect(inferred("func f(_ x: (low: Int, high: Int)) -> Int { x.low }", "f") == [])
        #expect(inferred("struct S { let n: Int }\nfunc f(_ x: S) -> Int { x.n }", "f") == [])
    }
}

@Suite struct FileWalkerTests {
    private func folder() throws -> URL {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/walker-tests/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aFolderWithoutSwiftFilesIsAnError() throws {
        let dir = try folder()
        defer { Cleanup.remove(dir) }
        #expect(throws: Config.ConfigError.self) {
            try FileWalker.swiftFiles(under: [dir.path], ignore: [])
        }
    }

    @Test func aLinkedFolderIsRead() throws {
        let dir = try folder()
        defer { Cleanup.remove(dir) }
        let real = dir.appendingPathComponent("real")
        let sources = dir.appendingPathComponent("Sources")
        let fm = FileManager.default
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try fm.createDirectory(at: sources, withIntermediateDirectories: true)
        try "let a = 1".write(to: real.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: sources.appendingPathComponent("App"), withDestinationURL: real)
        try fm.createSymbolicLink(at: real.appendingPathComponent("loop"), withDestinationURL: sources)
        let found = try FileWalker.swiftFiles(under: [sources.path], ignore: [])
        #expect(found == [sources.path + "/App/A.swift"])
    }
}
