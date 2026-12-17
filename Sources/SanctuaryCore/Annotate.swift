import SwiftParser
import SwiftSyntax

/// One declaration that `require_annotations` checks, as the solver saw it: whether it already has an
/// annotation (its own or an inherited one, or `default_pure`), and what it infers.
public struct AnnotationSite: Sendable, Equatable {
    /// The file the declaration is in, as the analysis names it.
    public var file: String
    /// The declaration's name token: the position of the property, subscript, `init`, `deinit` or `func` name.
    public var key: SourceLoc
    public var name: String
    public var covered: Bool
    /// The inferred effects with every implied one dropped (`EffectModel.minimal`), sorted by name.
    public var effects: [EffectName]
    /// The unknown callee the `.unknown` comes from, when the inferred set contains `.unknown`.
    public var unknownCallee: String?

    public init(
        file: String, key: SourceLoc, name: String, covered: Bool, effects: [EffectName],
        unknownCallee: String?
    ) {
        self.file = file
        self.key = key
        self.name = name
        self.covered = covered
        self.effects = effects
        self.unknownCallee = unknownCallee
    }
}

/// One annotation that `sanctuary annotate` inserts (or would insert in a dry run).
public struct AnnotationEdit: Sendable, Equatable {
    public var file: String
    public var line: Int
    public var name: String
    /// `@Pure`, or `@Effects(.db, .log)`.
    public var annotation: String
}

/// A declaration whose inferred set contains `.unknown`: it is listed, not annotated.
public struct UnknownDeclaration: Sendable, Equatable {
    public var file: String
    public var line: Int
    public var name: String
    public var callee: String?
}

/// The result of `Annotator.plan`: what to insert, what is left alone, and the new text of each edited file.
public struct AnnotatePlan: Sendable {
    public var edits: [AnnotationEdit] = []
    public var unknown: [UnknownDeclaration] = []
    /// Declarations whose annotation could not be placed in the syntax tree. A non-empty list is an internal
    /// error: nothing should be written.
    public var unplaced: [SourceLoc] = []
    /// The new text of every file that gets an edit. Files without edits are absent.
    public var rewritten: [String: String] = [:]
    /// Files left alone because their module cannot see the `Sanctuary` macros, with the reason.
    public var skipped: [SkippedFile] = []

    /// One line per planned insertion, one per unknown declaration, then one per skipped file.
    public var outputLines: [String] {
        edits.map { "\($0.file):\($0.line): \($0.name) -> \($0.annotation)" }
            + unknown.map { u in
                "unknown: \(u.file):\(u.line) \(u.name) (first unknown callee: \(u.callee ?? "?"))"
            }
            + skipped.map { "skipped: \($0.file) (\($0.reason))" }
    }

    public var summary: String {
        let pure = edits.filter { $0.annotation == "@Pure" }.count
        let files = Set(edits.map(\.file)).count
        return "annotate: \(edits.count) declarations (\(pure) @Pure, \(edits.count - pure) @Effects), "
            + "\(unknown.count) left unannotated (unknown), \(files) files"
            + (skipped.isEmpty ? "" : ", \(skipped.count) files skipped (module cannot see Sanctuary)")
    }
}

/// `sanctuary annotate`: plans and performs the insertion of the inferred annotation on every declaration that
/// `require_annotations` checks and that has none. The analysis is `Analyzer.analyzeWithSites`, the same run as
/// `check`; this file only decides what to write and writes it with trivia-preserving rewriting.
public enum Annotator {
    /// The plan for `sites` over `inputs`. `only` restricts the files that are edited (glob patterns, as in
    /// `require_annotations`); an empty list edits every file. Dependency inputs are never edited.
    ///
    /// With `checkModules`, a file is edited only when its module can see the macros (see `ModuleVisibility`);
    /// the others are listed in `skipped`, once each, with the reason, and none of their declarations is planned.
    public static func plan(
        _ inputs: [SourceInput], sites: [AnnotationSite], only: [String] = [], checkModules: Bool = false
    ) -> AnnotatePlan {
        var plan = AnnotatePlan()
        var pendingByFile: [String: [SourceLoc: AttributeSyntax]] = [:]
        let visibility = ModuleVisibility(inputs)
        var skipped: [String: String] = [:]
        for s in sites where !s.covered && (only.isEmpty || only.contains { globMatches($0, s.file) }) {
            if checkModules, let reason = visibility.reasonInvisible(s.file) {
                skipped[s.file] = reason
                continue
            }
            if s.effects.contains("unknown") {
                plan.unknown.append(
                    UnknownDeclaration(file: s.file, line: s.key.line, name: s.name, callee: s.unknownCallee))
                continue
            }
            let annotation =
                s.effects.isEmpty
                ? "@Pure" : "@Effects(" + s.effects.map { "." + $0 }.joined(separator: ", ") + ")"
            guard let attribute = AnnotationRewriter.annotationAttribute(annotation) else {
                plan.unplaced.append(s.key)
                continue
            }
            plan.edits.append(
                AnnotationEdit(file: s.file, line: s.key.line, name: s.name, annotation: annotation))
            pendingByFile[s.file, default: [:]][s.key] = attribute
        }
        plan.skipped = skipped.keys.sorted().map { SkippedFile(file: $0, reason: skipped[$0] ?? "") }
        plan.edits.sort { ($0.file, $0.line) < ($1.file, $1.line) }
        plan.unknown.sort { ($0.file, $0.line) < ($1.file, $1.line) }

        for input in inputs where input.package == nil {
            guard let pending = pendingByFile[input.path] else { continue }
            let tree = Parser.parse(source: input.text)
            let rewriter = AnnotationRewriter(path: input.path, tree: tree, pending: pending)
            let edited = rewriter.rewrite(tree).as(SourceFileSyntax.self) ?? tree
            plan.unplaced += rewriter.pending.keys.sorted { ($0.line, $0.column) < ($1.line, $1.column) }
            let withImport = addSanctuaryImport(edited)
            plan.rewritten[input.path] = withImport.description
        }
        // An edit that was not placed is not planned.
        let unplaced = Set(plan.unplaced)
        plan.edits.removeAll { edit in unplaced.contains { $0.file == edit.file && $0.line == edit.line } }
        return plan
    }

    /// Adds `import Sanctuary` after the last import, once, when the file has an annotation and lacks it.
    static func addSanctuaryImport(_ file: SourceFileSyntax) -> SourceFileSyntax {
        var items = Array(file.statements)
        let imports = items.indices.filter { items[$0].item.is(ImportDeclSyntax.self) }
        let hasIt = imports.contains { i in
            items[i].item.as(ImportDeclSyntax.self)?.path.map { $0.name.text } == ["Sanctuary"]
        }
        guard !hasIt else { return file }
        // Parsed from text, so the node carries no trivia of its own. After an import the new line starts with a
        // newline; with no import the new line ends with one, since nothing else ends it.
        guard
            let parsed = Parser.parse(source: "import Sanctuary").statements.first?.item.as(
                ImportDeclSyntax.self)
        else { return file }
        var decl = parsed.with(
            \.importKeyword,
            parsed.importKeyword.with(\.leadingTrivia, imports.isEmpty ? Trivia() : .newlines(1)))
        if imports.isEmpty, let component = decl.path.first {
            decl = decl.with(
                \.path,
                ImportPathComponentListSyntax([
                    component.with(\.name, component.name.with(\.trailingTrivia, .newlines(1)))
                ]))
        }
        // Sorted plain imports (swift-format's OrderedImports): the new line goes at its sorted position. It takes
        // the leading trivia of the import it precedes, which then starts with the newline that ends the new line.
        if let next = sortedInsertionIndex(items, imports),
            let nextDecl = items[next].item.as(ImportDeclSyntax.self)
        {
            decl = decl.with(
                \.importKeyword,
                decl.importKeyword.with(\.leadingTrivia, nextDecl.importKeyword.leadingTrivia))
            let shifted = nextDecl.with(
                \.importKeyword, nextDecl.importKeyword.with(\.leadingTrivia, .newlines(1)))
            items[next] = CodeBlockItemSyntax(item: .decl(DeclSyntax(shifted)))
            items.insert(CodeBlockItemSyntax(item: .decl(DeclSyntax(decl))), at: next)
            return file.with(\.statements, CodeBlockItemListSyntax(items))
        }
        let item = CodeBlockItemSyntax(item: .decl(DeclSyntax(decl)))
        items.insert(item, at: (imports.last.map { $0 + 1 }) ?? 0)
        return file.with(\.statements, CodeBlockItemListSyntax(items))
    }

    /// The index of the first import that sorts after `import Sanctuary`, when every import of the file is a plain
    /// `import X` and the imports are already sorted by their UTF-8 bytes. Nil otherwise: the caller keeps the
    /// insertion after the last import.
    static func sortedInsertionIndex(_ items: [CodeBlockItemSyntax], _ imports: [Int]) -> Int? {
        let decls = imports.compactMap { items[$0].item.as(ImportDeclSyntax.self) }
        guard decls.count == imports.count,
            decls.allSatisfy({
                $0.attributes.isEmpty && $0.modifiers.isEmpty && $0.importKindSpecifier == nil
            })
        else { return nil }
        let names = decls.map { $0.path.map { $0.name.text }.joined(separator: ".") }
        func precedes(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }
        guard zip(names, names.dropFirst()).allSatisfy({ $0 == $1 || precedes($0, $1) }) else { return nil }
        guard let i = names.firstIndex(where: { precedes("Sanctuary", $0) }) else { return nil }
        return imports[i]
    }
}

/// Inserts the planned annotation above the first modifier (or keyword) of each target declaration. A declaration's
/// attributes stay where they are, the annotation becomes the last attribute, and the doc comment stays above it.
private final class AnnotationRewriter: SyntaxRewriter {
    let path: String
    let converter: SourceLocationConverter
    /// Targets not yet placed. What remains after the rewrite could not be placed.
    var pending: [SourceLoc: AttributeSyntax]

    init(path: String, tree: SourceFileSyntax, pending: [SourceLoc: AttributeSyntax]) {
        self.path = path
        self.converter = SourceLocationConverter(fileName: path, tree: tree)
        self.pending = pending
    }

    /// The same position `Collector.loc` reports for a node: where its text starts, after leading trivia.
    private func key(_ token: TokenSyntax) -> SourceLoc {
        let l = converter.location(for: token.positionAfterSkippingLeadingTrivia)
        return SourceLoc(file: path, line: l.line, column: l.column)
    }

    private func take(_ token: TokenSyntax) -> AttributeSyntax? {
        pending.removeValue(forKey: key(token))
    }

    override func visit(_ node: FunctionDeclSyntax) -> DeclSyntax {
        let inner = super.visit(node)
        guard let attribute = take(node.name), let decl = inner.as(FunctionDeclSyntax.self) else {
            return inner
        }
        let placed = Self.place(
            attribute, attributes: decl.attributes, modifiers: decl.modifiers, keyword: decl.funcKeyword)
        return DeclSyntax(
            decl.with(\.attributes, placed.attributes).with(\.modifiers, placed.modifiers)
                .with(\.funcKeyword, placed.keyword))
    }

    override func visit(_ node: InitializerDeclSyntax) -> DeclSyntax {
        let inner = super.visit(node)
        guard let attribute = take(node.initKeyword), let decl = inner.as(InitializerDeclSyntax.self) else {
            return inner
        }
        let placed = Self.place(
            attribute, attributes: decl.attributes, modifiers: decl.modifiers, keyword: decl.initKeyword)
        return DeclSyntax(
            decl.with(\.attributes, placed.attributes).with(\.modifiers, placed.modifiers)
                .with(\.initKeyword, placed.keyword))
    }

    override func visit(_ node: DeinitializerDeclSyntax) -> DeclSyntax {
        let inner = super.visit(node)
        guard let attribute = take(node.deinitKeyword), let decl = inner.as(DeinitializerDeclSyntax.self)
        else {
            return inner
        }
        let placed = Self.place(
            attribute, attributes: decl.attributes, modifiers: decl.modifiers, keyword: decl.deinitKeyword)
        return DeclSyntax(
            decl.with(\.attributes, placed.attributes).with(\.modifiers, placed.modifiers)
                .with(\.deinitKeyword, placed.keyword))
    }

    override func visit(_ node: SubscriptDeclSyntax) -> DeclSyntax {
        let inner = super.visit(node)
        guard let attribute = take(node.subscriptKeyword), let decl = inner.as(SubscriptDeclSyntax.self)
        else {
            return inner
        }
        let placed = Self.place(
            attribute, attributes: decl.attributes, modifiers: decl.modifiers, keyword: decl.subscriptKeyword)
        return DeclSyntax(
            decl.with(\.attributes, placed.attributes).with(\.modifiers, placed.modifiers)
                .with(\.subscriptKeyword, placed.keyword))
    }

    /// A property is one declaration: its annotation goes on the `var`, once, whatever its accessors are.
    override func visit(_ node: VariableDeclSyntax) -> DeclSyntax {
        let inner = super.visit(node)
        guard let decl = inner.as(VariableDeclSyntax.self) else { return inner }
        var target: AttributeSyntax?
        for binding in node.bindings where target == nil {
            if let id = binding.pattern.as(IdentifierPatternSyntax.self) { target = take(id.identifier) }
        }
        guard let attribute = target else { return inner }
        let placed = Self.place(
            attribute, attributes: decl.attributes, modifiers: decl.modifiers, keyword: decl.bindingSpecifier)
        return DeclSyntax(
            decl.with(\.attributes, placed.attributes).with(\.modifiers, placed.modifiers)
                .with(\.bindingSpecifier, placed.keyword))
    }

    /// The attributes, modifiers and introducer keyword of a declaration once `text` is inserted above its first
    /// modifier or keyword. The new attribute takes the leading trivia of that token (the doc comment and the
    /// line break before it). The token then starts a new line at the declaration's indentation.
    static func place(
        _ attribute: AttributeSyntax, attributes: AttributeListSyntax, modifiers: DeclModifierListSyntax,
        keyword: TokenSyntax
    ) -> (attributes: AttributeListSyntax, modifiers: DeclModifierListSyntax, keyword: TokenSyntax) {
        var mods = Array(modifiers)
        var introducer = keyword
        let anchorLead: Trivia
        if let first = mods.first {
            anchorLead = first.name.leadingTrivia
            mods[0] = first.with(\.name, first.name.with(\.leadingTrivia, ownLine(anchorLead)))
        } else {
            anchorLead = keyword.leadingTrivia
            introducer = keyword.with(\.leadingTrivia, ownLine(anchorLead))
        }
        var attrs = Array(attributes)
        attrs.append(.attribute(attribute.with(\.leadingTrivia, anchorLead)))
        return (AttributeListSyntax(attrs), DeclModifierListSyntax(mods), introducer)
    }

    /// A line break followed by the indentation that trails `lead`: where a declaration starts its own line.
    static func ownLine(_ lead: Trivia) -> Trivia {
        let indent = Array(
            lead.reversed().prefix { piece in
                if case .spaces = piece { return true }
                if case .tabs = piece { return true }
                return false
            }.reversed())
        return Trivia(pieces: [.newlines(1)] + indent)
    }

    /// The attribute `text` (`@Pure` or `@Effects(...)`), parsed from its spelling; nil when it does not parse.
    static func annotationAttribute(_ text: String) -> AttributeSyntax? {
        let parsed = Parser.parse(source: "\(text)\nfunc _sanctuary() {}\n")
        guard let decl = parsed.statements.first?.item.as(FunctionDeclSyntax.self),
            case .attribute(let attr)? = decl.attributes.first
        else { return nil }
        return attr
    }
}

extension Solver {
    /// The declaration as the user names it: a property by its name, not by one accessor.
    fileprivate func siteName(_ f: FuncInfo) -> String {
        guard f.kind.isAccessor else { return f.qualifiedName }
        return f.typeName.map { "\($0).\(f.name)" } ?? f.name
    }

    /// What `sanctuary annotate` needs for each declaration `require_annotations` checks. Valid after `run()`.
    func annotationSites() -> [AnnotationSite] {
        declarationGroups().compactMap { nodes -> AnnotationSite? in
            guard let first = nodes.first else { return nil }
            let inferred = Set(nodes.flatMap { eff[$0.id] ?? [] })
            let unknownNode = nodes.first { (eff[$0.id] ?? []).contains("unknown") }
            return AnnotationSite(
                file: first.loc.file, key: first.ownerLoc ?? first.loc, name: siteName(first),
                covered: nodes.contains { $0.declared != nil || !requirements(for: $0).isEmpty },
                effects: model.minimal(inferred),
                unknownCallee: unknownNode.map { unknownOrigin($0, "unknown").leaf })
        }
    }
}

/// A file `annotate` did not edit, and why.
public struct SkippedFile: Sendable, Equatable {
    public var file: String
    public var reason: String
}

/// Which files can take `@Pure` and `@Effects`: those of a module that can see the `Sanctuary` macros.
///
/// The rule: a module can see them when at least one of its files, edited or not, imports `Sanctuary`. A module
/// whose files import it depends on the library, so `import Sanctuary` in another of its files resolves; a module
/// no file of which imports it may not depend on it (a real-world codebase: CInterop, SQLSpike, TestSupport), and
/// an inserted macro would break its build. The cost is that a module adopting the tool needs the dependency and
/// one `import Sanctuary` by hand first; the skip reason says so. A module is the directory under the last
/// `Sources` component of the path (SwiftPM's layout); a file outside that layout is a module of its own directory.
struct ModuleVisibility {
    private var importing: Set<String> = []

    init(_ inputs: [SourceInput]) {
        for input in inputs where input.package == nil && Self.importsSanctuary(input.text) {
            importing.insert(Self.module(of: input.path))
        }
    }

    /// Nil when `file`'s module imports `Sanctuary` somewhere; otherwise the reason it cannot be edited.
    func reasonInvisible(_ file: String) -> String? {
        let module = Self.module(of: file)
        if importing.contains(module) { return nil }
        let name = module.split(separator: "/").last.map(String.init) ?? module
        return "module '\(name)' has no file importing Sanctuary; add the dependency and one import first"
    }

    /// The module directory of `path`.
    static func module(of path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if let i = parts.lastIndex(of: "Sources"), i + 2 < parts.count {
            return parts[...(i + 1)].joined(separator: "/")
        }
        return parts.dropLast().joined(separator: "/")
    }

    /// A line `import Sanctuary` or `@_exported import Sanctuary`, not in a comment.
    static func importsSanctuary(_ text: String) -> Bool {
        text.split(separator: "\n", omittingEmptySubsequences: true).contains { line in
            let t = line.drop { $0 == " " || $0 == "\t" }
            let rest = t.hasPrefix("@_exported") ? t.dropFirst("@_exported".count).drop { $0 == " " } : t
            guard rest.hasPrefix("import ") else { return false }
            let name = rest.dropFirst("import ".count).drop { $0 == " " }
            return name == "Sanctuary" || name.hasPrefix("Sanctuary ") || name.hasPrefix("Sanctuary//")
        }
    }
}
