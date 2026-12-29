import SwiftSyntax

/// The uses in a file of macros that the analysis does not know, and which of them an expansion comes from.
final class MacroUses: SyntaxAnyVisitor {
    private(set) var all: [MacroUse] = []
    /// The attributes of the declaration around the current node, outermost first.
    private var around: [[MacroUse]] = []
    /// By the offset where code for a declaration is put: its own attributes, and those of the types around it, which
    /// can add attributes to it.
    private var places: [Int: [MacroUse]] = [:]
    private let converter: SourceLocationConverter

    private let path: String

    private init(_ tree: SourceFileSyntax, path: String) {
        self.path = path
        converter = SourceLocationConverter(fileName: "", tree: tree)
        super.init(viewMode: .sourceAccurate)
    }

    static func find(in tree: SourceFileSyntax, path: String) -> MacroUses {
        let v = MacroUses(tree, path: path)
        v.walk(tree)
        return v
    }

    /// Macros whose code the analysis accounts for without reading it.
    static func isKnown(_ e: MacroExpansion) -> Bool {
        guard let n = e.name else { return false }
        return e.kind == .freestanding ? LanguageSupport.pureMacros.contains(n) : isKnownAttribute(n)
    }

    private static func isKnownAttribute(_ name: String) -> Bool {
        KnownAttributes.names.contains(name) || KnownAttributes.onTypes.contains(name)
            || KnownAttributes.builders.contains(name) || WrapperCatalog.pureWrappers.contains(name)
            || ["Pure", "Effects", "ObservationIgnored"].contains(name)
    }

    /// The uses that the expansion put at `offset` may come from.
    func behind(_ e: MacroExpansion, at offset: Int) -> [MacroUse] {
        if e.kind == .freestanding {
            return all.filter {
                !$0.isAttribute && $0.at.line == e.start.line && $0.at.column == e.start.column
            }
        }
        let near = places[offset] ?? []
        let named = near.filter { $0.name == e.name }
        return named.isEmpty ? near : named
    }

    private func key(_ p: AbsolutePosition) -> LocKey {
        let l = converter.location(for: p)
        return LocKey(file: path, line: l.line, column: l.column)
    }

    // MARK: declarations

    private func attributes(_ list: AttributeListSyntax) -> [MacroUse] {
        list.compactMap { $0.as(AttributeSyntax.self) }.compactMap { a in
            let name = Syntactic.simpleName(a.attributeName)
            guard !Self.isKnownAttribute(name) else { return nil }
            return MacroUse(
                name: name, at: key(a.positionAfterSkippingLeadingTrivia),
                nameAt: key(a.attributeName.positionAfterSkippingLeadingTrivia), isAttribute: true)
        }
    }

    override func visitAny(_ n: Syntax) -> SyntaxVisitorContinueKind {
        if let m = n.asProtocol((any FreestandingMacroExpansionSyntax).self),
            !LanguageSupport.pureMacros.contains(m.macroName.text)
        {
            all.append(
                MacroUse(
                    name: m.macroName.text, at: key(m.pound.positionAfterSkippingLeadingTrivia),
                    nameAt: key(m.macroName.positionAfterSkippingLeadingTrivia), isAttribute: false))
        }
        if let d = Self.attributed(n) {
            let own = attributes(d.attributes)
            all += own
            let reach = around.flatMap { $0 } + own
            if !reach.isEmpty { note(n, reach) }
            around.append(own)
        }
        return .visitChildren
    }

    override func visitAnyPost(_ n: Syntax) {
        if Self.attributed(n) != nil { around.removeLast() }
    }

    private static func attributed(_ n: Syntax) -> (any WithAttributesSyntax)? {
        n.is(DeclSyntax.self) ? n.asProtocol((any WithAttributesSyntax).self) : nil
    }

    private func note(_ n: Syntax, _ uses: [MacroUse]) {
        var ends = [n.endPositionBeforeTrailingTrivia]
        if let g = n.asProtocol((any DeclGroupSyntax).self) {
            ends.append(g.memberBlock.rightBrace.positionAfterSkippingLeadingTrivia)
        }
        if let v = n.as(VariableDeclSyntax.self) {
            for b in v.bindings {
                ends += [b.endPositionBeforeTrailingTrivia, b.pattern.endPositionBeforeTrailingTrivia]
            }
        }
        if let f = n.as(FunctionDeclSyntax.self)?.body { ends.append(f.leftBrace.endPosition) }
        for e in ends where places[e.utf8Offset] == nil { places[e.utf8Offset] = uses }
    }
}
