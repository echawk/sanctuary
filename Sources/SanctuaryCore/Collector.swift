import SwiftParser
import SwiftSyntax

/// What a new call-graph node is built from.
struct NodeSpec {
    var name: String
    var kind: FuncKind
    var loc: SourceLoc
    var hasBody: Bool
    var params: [ParamInfo] = []
    var paramNames: [String] = []
    /// Attribute lists in order of precedence: the last list that names a sanctuary attribute wins.
    var attrs: [AttributeListSyntax] = []
    var accessor: String?
    var runsOnRead = false
    /// Where the owning property or subscript is declared (accessor nodes only).
    var ownerLoc: SourceLoc?
}

/// A property or subscript whose accessors are collected as nodes.
private struct Owner {
    var name: String
    var params: [ParamInfo]
    var paramNames: [String]
    var attrs: AttributeListSyntax
    var runsOnRead: Bool
    var at: SourceLoc

    func spec(_ kind: FuncKind, accessor: String, at loc: SourceLoc) -> NodeSpec {
        NodeSpec(
            name: name, kind: kind, loc: loc, hasBody: true, params: params,
            paramNames: paramNames + ["newValue", "oldValue"], attrs: [attrs], accessor: accessor,
            runsOnRead: runsOnRead, ownerLoc: at)
    }
}

/// One pass over a parsed file: declarations, call sites, annotations and
/// mutable-global declarations. No semantic information is available.
final class Collector: SyntaxVisitor {
    let path: String
    let converter: SourceLocationConverter
    var facts: ProgramFacts
    private var nextID: Int
    private var typeStack: [String] = []
    private var funcStack: [FuncInfo] = []
    private var protocolStack: [Bool] = []
    /// Per property or subscript declaration: its accessor owner, and whether a node was pushed for it.
    private var scopes: [(owner: Owner?, pushed: Bool)] = []
    private var accessorPushed: [Bool] = []
    private let defaultPure: Bool
    /// Depth of closures, blocks and accessors: declarations inside are locals, never globals.
    private var nested = 0
    /// Expressions that are assignment targets or `inout` arguments.
    private var writes: [SyntaxIdentifier: Access] = [:]

    init(path: String, tree: SourceFileSyntax, facts: ProgramFacts, defaultPure: Bool) {
        self.path = path
        self.converter = SourceLocationConverter(fileName: path, tree: tree)
        self.facts = facts
        self.nextID = facts.funcs.count
        self.defaultPure = defaultPure
        super.init(viewMode: .sourceAccurate)
    }

    private func loc(_ node: some SyntaxProtocol) -> SourceLoc {
        let l = converter.location(for: node.positionAfterSkippingLeadingTrivia)
        return SourceLoc(file: path, line: l.line, column: l.column)
    }

    // MARK: types

    private func enter(
        name: String, inheritance: InheritanceClauseSyntax?, isProtocol: Bool = false, declares: Bool = true
    ) {
        typeStack.append(name)
        protocolStack.append(isProtocol)
        if declares { facts.typeNames.insert(name) }
        for t in inheritance?.inheritedTypes ?? [] {
            facts.conforms[name, default: []].insert(Syntactic.simpleName(t.type))
        }
    }

    private func leave() {
        typeStack.removeLast()
        protocolStack.removeLast()
    }

    override func visit(_ n: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: n.name.text, inheritance: n.inheritanceClause)
        return .visitChildren
    }
    override func visitPost(_ n: StructDeclSyntax) { leave() }
    override func visit(_ n: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: n.name.text, inheritance: n.inheritanceClause)
        return .visitChildren
    }
    override func visitPost(_ n: ClassDeclSyntax) { leave() }
    override func visit(_ n: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: n.name.text, inheritance: n.inheritanceClause)
        return .visitChildren
    }
    override func visitPost(_ n: ActorDeclSyntax) { leave() }
    override func visit(_ n: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: n.name.text, inheritance: n.inheritanceClause)
        return .visitChildren
    }
    override func visitPost(_ n: EnumDeclSyntax) { leave() }
    override func visit(_ n: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: n.name.text, inheritance: n.inheritanceClause, isProtocol: true)
        return .visitChildren
    }
    override func visitPost(_ n: ProtocolDeclSyntax) { leave() }
    override func visit(_ n: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: Syntactic.simpleName(n.extendedType), inheritance: n.inheritanceClause, declares: false)
        return .visitChildren
    }
    override func visitPost(_ n: ExtensionDeclSyntax) { leave() }

    override func visit(_ n: EnumCaseElementSyntax) -> SyntaxVisitorContinueKind {
        facts.enumCases.insert(n.name.text)
        return .skipChildren
    }

    // MARK: nodes

    private func begin(_ spec: NodeSpec) {
        let isReq =
            protocolStack.last == true && !spec.hasBody
            && (spec.kind == .function || spec.kind == .initializer)
        let f = FuncInfo(
            id: nextID, name: spec.name, typeName: typeStack.last, kind: isReq ? .requirement : spec.kind,
            params: spec.params, loc: spec.loc, hasBody: spec.hasBody)
        nextID += 1
        f.locals.formUnion(spec.paramNames)
        f.accessorName = spec.accessor
        f.runsOnRead = spec.runsOnRead
        f.ownerLoc = spec.ownerLoc
        for list in spec.attrs { parseAnnotations(list, into: f) }
        if f.declared == nil, defaultPure, spec.hasBody {
            f.declared = []
            f.pureByConfig = true
        }
        if spec.kind == .function, let outer = funcStack.last {
            f.parent = outer
            outer.localFuncs.insert(spec.name)
        }
        facts.funcs.append(f)
        funcStack.append(f)
    }

    private static let sanctuaryAttributes: Set<String> = [
        "Pure", "Sanctuary.Pure", "Effects", "Sanctuary.Effects",
    ]

    private func parseAnnotations(_ attrs: AttributeListSyntax, into f: FuncInfo) {
        let names = attrs.compactMap { $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription }
        if names.contains(where: Self.sanctuaryAttributes.contains) {
            f.declared = nil  // an inner annotation replaces an outer one
        }
        for case .attribute(let a) in attrs {
            let attrName = a.attributeName.trimmedDescription
            if attrName == "Pure" || attrName == "Sanctuary.Pure" {
                f.declared = f.declared ?? []
            } else if attrName == "Effects" || attrName == "Sanctuary.Effects" {
                var set = f.declared ?? []
                if case .argumentList(let args) = a.arguments {
                    for arg in args { addEffect(arg, to: &set, of: f) }
                }
                f.declared = set
            }
        }
    }

    private func addEffect(_ arg: LabeledExprSyntax, to set: inout Set<EffectName>, of f: FuncInfo) {
        if let m = arg.expression.as(MemberAccessExprSyntax.self) {
            set.insert(m.declName.baseName.text)
        } else {
            let text = arg.expression.trimmedDescription
            f.annotationErrors.append(
                (loc(arg), "unsupported @Effects argument '\(text)'; use a leading-dot effect such as .db"))
        }
    }

    override func visit(_ n: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        let clause = n.signature.parameterClause
        begin(
            NodeSpec(
                name: n.name.text, kind: .function, loc: loc(n.name), hasBody: n.body != nil,
                params: Syntactic.paramInfos(clause, unlabeled: Syntactic.isOperatorName(n.name.text)),
                paramNames: Syntactic.paramNames(clause), attrs: [n.attributes]))
        return .visitChildren
    }
    override func visitPost(_ n: FunctionDeclSyntax) { funcStack.removeLast() }

    override func visit(_ n: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        let clause = n.signature.parameterClause
        begin(
            NodeSpec(
                name: "init", kind: .initializer, loc: loc(n.initKeyword), hasBody: n.body != nil,
                params: Syntactic.paramInfos(clause), paramNames: Syntactic.paramNames(clause),
                attrs: [n.attributes]))
        return .visitChildren
    }
    override func visitPost(_ n: InitializerDeclSyntax) { funcStack.removeLast() }

    override func visit(_ n: DeinitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        begin(
            NodeSpec(
                name: "deinit", kind: .deinitializer, loc: loc(n.deinitKeyword), hasBody: n.body != nil,
                attrs: [n.attributes]))
        return .visitChildren
    }
    override func visitPost(_ n: DeinitializerDeclSyntax) { funcStack.removeLast() }

    // MARK: properties, subscripts and accessors

    private func accessorSpec(_ owner: Owner, specifier: String, at here: SourceLoc) -> NodeSpec? {
        switch specifier {
        case "get", "_read", "unsafeAddress": return owner.spec(.getter, accessor: "get", at: here)
        case "set", "_modify", "unsafeMutableAddress": return owner.spec(.setter, accessor: "set", at: here)
        case "willSet", "didSet": return owner.spec(.observer, accessor: specifier, at: here)
        default: return nil
        }
    }

    /// Starts the nodes of a property or subscript declaration. A stored property with an initialiser
    /// (and at most observers) is one `propertyInit` node; a getter shorthand is one getter node;
    /// explicit accessors become nodes in `visit(AccessorDeclSyntax)`.
    private func openScope(
        _ owner: Owner, block: AccessorBlockSyntax?, initializer: Bool, at node: some SyntaxProtocol
    ) {
        let here = loc(node)
        var pushed = false
        var accessorOwner: Owner?
        switch block?.accessors {
        case .getter:
            begin(owner.spec(.getter, accessor: "get", at: here))
            // The index records a shorthand getter at its opening brace, not at the name.
            funcStack.last?.defLoc = block.map { loc($0) }
            pushed = true
        case .accessors(let list):
            accessorOwner = owner
            let explicit = ["get", "set", "_read", "_modify"]
            if initializer, !list.contains(where: { explicit.contains($0.accessorSpecifier.text) }) {
                begin(owner.spec(.propertyInit, accessor: "init", at: here))
                pushed = true
            }
        case nil:
            if initializer {
                begin(owner.spec(.propertyInit, accessor: "init", at: here))
                pushed = true
            }
        }
        scopes.append((accessorOwner, pushed))
    }

    private func closeScope() {
        if scopes.removeLast().pushed { funcStack.removeLast() }
    }

    override func visit(_ n: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
        guard funcStack.isEmpty, let id = n.pattern.as(IdentifierPatternSyntax.self),
            let decl = n.parent?.parent?.as(VariableDeclSyntax.self)
        else {
            scopes.append((nil, false))
            return .visitChildren
        }
        let mods = decl.modifiers.map(\.name.text)
        let global = mods.contains("static") || mods.contains("class") || typeStack.isEmpty
        let owner = Owner(
            name: id.identifier.text, params: [], paramNames: [], attrs: decl.attributes,
            runsOnRead: global || mods.contains("lazy"), at: loc(id))
        openScope(owner, block: n.accessorBlock, initializer: n.initializer != nil, at: id)
        return .visitChildren
    }
    override func visitPost(_ n: PatternBindingSyntax) { closeScope() }

    override func visit(_ n: SubscriptDeclSyntax) -> SyntaxVisitorContinueKind {
        guard funcStack.isEmpty else {
            scopes.append((nil, false))
            return .visitChildren
        }
        let clause = n.parameterClause
        let owner = Owner(
            name: "subscript", params: Syntactic.subscriptParams(clause),
            paramNames: Syntactic.paramNames(clause), attrs: n.attributes, runsOnRead: false,
            at: loc(n.subscriptKeyword))
        openScope(owner, block: n.accessorBlock, initializer: false, at: n.subscriptKeyword)
        return .visitChildren
    }
    override func visitPost(_ n: SubscriptDeclSyntax) { closeScope() }

    override func visit(_ n: AccessorDeclSyntax) -> SyntaxVisitorContinueKind {
        nested += 1
        var pushed = false
        if n.body != nil, let owner = scopes.last?.owner,
            var spec = accessorSpec(owner, specifier: n.accessorSpecifier.text, at: loc(n.accessorSpecifier))
        {
            spec.attrs = [owner.attrs, n.attributes]
            if let p = n.parameters?.name.text { spec.paramNames.append(p) }
            begin(spec)
            pushed = true
        }
        accessorPushed.append(pushed)
        return .visitChildren
    }
    override func visitPost(_ n: AccessorDeclSyntax) {
        nested -= 1
        if accessorPushed.removeLast() { funcStack.removeLast() }
    }

    // MARK: variables and globals

    override func visit(_ n: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        let isLet = n.bindingSpecifier.tokenKind == .keyword(.let)
        let mods = n.modifiers
        let isStatic = mods.contains { $0.name.text == "static" || $0.name.text == "class" }
        let unsafeIso = mods.contains { $0.name.text == "nonisolated" && $0.detail?.detail.text == "unsafe" }
        if funcStack.isEmpty, nested == 0, isStatic || typeStack.isEmpty {
            for b in n.bindings {
                guard let id = b.pattern.as(IdentifierPatternSyntax.self) else { continue }
                guard Self.isStored(b.accessorBlock), !isLet || unsafeIso else { continue }
                if let t = typeStack.last {
                    facts.staticVars[t, default: []].insert(id.identifier.text)
                    facts.mutableVarLocs.append(loc(id))
                } else {
                    facts.globalVars.insert(id.identifier.text)
                    facts.mutableVarLocs.append(loc(id))
                }
            }
        }
        return .visitChildren
    }

    private static func isStored(_ block: AccessorBlockSyntax?) -> Bool {
        guard let block else { return true }
        switch block.accessors {
        case .getter: return false
        case .accessors(let list):
            return list.contains { ["willSet", "didSet"].contains($0.accessorSpecifier.text) }
        }
    }

    override func visit(_ n: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        nested += 1
        return .visitChildren
    }
    override func visitPost(_ n: ClosureExprSyntax) { nested -= 1 }
    override func visit(_ n: CodeBlockSyntax) -> SyntaxVisitorContinueKind {
        nested += 1
        return .visitChildren
    }
    override func visitPost(_ n: CodeBlockSyntax) { nested -= 1 }

    override func visit(_ n: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
        funcStack.last?.locals.insert(n.identifier.text)
        return .visitChildren
    }
    override func visit(_ n: ClosureParameterSyntax) -> SyntaxVisitorContinueKind {
        funcStack.last?.locals.insert((n.secondName ?? n.firstName).text)
        return .visitChildren
    }
    override func visit(_ n: ClosureShorthandParameterSyntax) -> SyntaxVisitorContinueKind {
        funcStack.last?.locals.insert(n.name.text)
        return .visitChildren
    }

    // MARK: references and calls

    override func visit(_ n: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
        let items = Array(n.elements)
        for (i, e) in items.enumerated() where i > 0 {
            if e.is(AssignmentExprSyntax.self) {
                writes[items[i - 1].id] = .write
            } else if let b = e.as(BinaryOperatorExprSyntax.self),
                Syntactic.compoundAssignments.contains(b.operator.text)
            {
                writes[items[i - 1].id] = .readWrite
            }
        }
        return .visitChildren
    }

    override func visit(_ n: InOutExprSyntax) -> SyntaxVisitorContinueKind {
        writes[n.expression.id] = .readWrite
        return .visitChildren
    }

    override func visit(_ n: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        if let m = n.parent?.as(MemberAccessExprSyntax.self), m.declName.id == n.id { return .visitChildren }
        guard let f = funcStack.last else { return .visitChildren }
        let name = n.baseName.text
        f.identRefs.append((name, loc(n)))
        if !Syntactic.isCallee(n), n.argumentNames == nil, !Syntactic.inAttribute(n) {
            f.propRefs.append(
                PropRef(
                    loc: loc(n), name: name, qualifier: nil, access: writes[n.id] ?? .read, display: name,
                    labels: nil, bare: true))
        }
        return .visitChildren
    }

    override func visit(_ n: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        guard let f = funcStack.last, !Syntactic.inAttribute(n) else { return .visitChildren }
        let name = n.declName.baseName.text
        let q = Syntactic.qualifierName(n.base)
        if let q { f.memberRefs.append((q, name, loc(n.declName))) }
        if !Syntactic.isCallee(n) {
            // Plain property reference, e.g. `Date.now`: the catalog or a source accessor may know it.
            let display = q.map { "\($0).\(name)" } ?? ".\(name)"
            f.calls.append(
                CallSite(
                    loc: loc(n.declName), kind: .member, qualifier: q, name: name, labels: nil,
                    display: display))
            f.propRefs.append(
                PropRef(
                    loc: loc(n.declName), name: name, qualifier: q, access: writes[n.id] ?? .read,
                    display: display, labels: nil))
        }
        return .visitChildren
    }

    override func visit(_ n: SubscriptCallExprSyntax) -> SyntaxVisitorContinueKind {
        guard let f = funcStack.last else { return .visitChildren }
        var labels = n.arguments.map { $0.label?.text ?? "_" }
        if n.trailingClosure != nil { labels.append("*") }
        f.propRefs.append(
            PropRef(
                loc: loc(n.leftSquare), name: "subscript",
                qualifier: Syntactic.qualifierName(n.calledExpression), access: writes[n.id] ?? .read,
                display: "subscript" + Syntactic.signature(labels), labels: labels))
        return .visitChildren
    }

    private func addOperator(_ token: TokenSyntax, arity: Int, at node: some SyntaxProtocol) {
        guard let f = funcStack.last else { return }
        f.calls.append(
            CallSite(
                loc: loc(node), kind: .op, qualifier: nil, name: token.text,
                labels: Array(repeating: "_", count: arity), display: token.text))
    }

    override func visit(_ n: BinaryOperatorExprSyntax) -> SyntaxVisitorContinueKind {
        addOperator(n.operator, arity: 2, at: n)
        return .visitChildren
    }
    override func visit(_ n: PrefixOperatorExprSyntax) -> SyntaxVisitorContinueKind {
        addOperator(n.operator, arity: 1, at: n)
        return .visitChildren
    }
    override func visit(_ n: PostfixOperatorExprSyntax) -> SyntaxVisitorContinueKind {
        addOperator(n.operator, arity: 1, at: n)
        return .visitChildren
    }

    override func visit(_ n: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        if funcStack.isEmpty || funcStack.last?.kind == .propertyInit,
            let decl = Syntactic.effectDeclaration(n)
        {
            facts.userEffects[decl.name] = decl.implies
            facts.effectDeclLocs[decl.name] = loc(n)
            return .visitChildren
        }
        if let f = funcStack.last { record(call: n, in: f) }
        return .visitChildren
    }

    private func record(call n: FunctionCallExprSyntax, in f: FuncInfo) {
        let labels = Syntactic.callLabels(n)
        let callee = Syntactic.unwrappedCallee(n)
        let sig = Syntactic.signature(labels)
        let here = loc(n.calledExpression)
        if let d = callee.as(DeclReferenceExprSyntax.self) {
            f.calls.append(
                CallSite(
                    loc: here, kind: .bare, qualifier: nil, name: d.baseName.text, labels: labels,
                    display: d.baseName.text + sig, nameLoc: loc(d)))
        } else if let m = callee.as(MemberAccessExprSyntax.self) {
            let q = Syntactic.qualifierName(m.base)
            let name = m.declName.baseName.text
            f.calls.append(
                CallSite(
                    loc: here, kind: .member, qualifier: q, name: name, labels: labels,
                    display: (q.map { "\($0).\(name)" } ?? ".\(name)") + sig, nameLoc: loc(m.declName)))
        } else if callee.is(ArrayExprSyntax.self) || callee.is(DictionaryExprSyntax.self)
            || callee.is(ClosureExprSyntax.self)
        {
            // `[Int]()`, `[K: V]()`: pure constructors. Immediately-applied closures are
            // analysed in place because the visitor descends into their bodies.
        } else {
            f.calls.append(
                CallSite(
                    loc: here, kind: .bare, qualifier: nil, name: "<expression>", labels: labels,
                    display: "(\(callee.trimmedDescription.prefix(30)))" + sig))
        }
    }
}
