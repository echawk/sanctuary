import SwiftParser
import SwiftSyntax

/// One pass over a parsed file: declarations, call sites, annotations and
/// mutable-global declarations. No semantic information is available.
final class Collector: SyntaxVisitor {
    let path: String
    let converter: SourceLocationConverter
    var facts: ProgramFacts
    var nextID: Int
    var typeStack: [String] = []
    /// Parallel to `typeStack`: the nested path of each type, from the outermost declaration.
    var pathStack: [String] = []
    var funcStack: [FuncInfo] = []
    var protocolStack: [Bool] = []
    /// Parallel to `typeStack`: declared as a struct, as an extension, and `public`, `open` or `package`.
    var structStack: [Bool] = []
    var extensionStack: [Bool] = []
    var openStack: [Bool] = []
    /// Per property or subscript declaration: its accessor owner, and whether a node was pushed for it.
    var scopes: [(owner: Owner?, pushed: Bool)] = []
    private var accessorPushed: [Bool] = []
    let defaultPure: Bool
    /// The file belongs to a dependency package.
    let dependency: Bool
    /// Depth of closures, blocks and accessors: declarations inside are locals, never globals.
    private var nested = 0
    /// Expressions that are assignment targets or `inout` arguments.
    private var writes: [SyntaxIdentifier: Access] = [:]

    init(
        path: String, tree: SourceFileSyntax, facts: ProgramFacts, defaultPure: Bool, dependency: Bool = false
    ) {
        self.dependency = dependency
        self.path = path
        self.converter = SourceLocationConverter(fileName: path, tree: tree)
        self.facts = facts
        self.nextID = facts.funcs.count
        self.defaultPure = defaultPure
        super.init(viewMode: .sourceAccurate)
    }

    func loc(_ node: some SyntaxProtocol) -> SourceLoc {
        let l = converter.location(for: node.positionAfterSkippingLeadingTrivia)
        return SourceLoc(file: path, line: l.line, column: l.column)
    }

    // MARK: types

    private func enter(
        name: String, inheritance: InheritanceClauseSyntax?, isProtocol: Bool = false, declares: Bool = true,
        writtenPath: String? = nil, modifiers: DeclModifierListSyntax = [], isStruct: Bool = false,
        isExtension: Bool = false
    ) {
        let typePath = writtenPath ?? (pathStack.last.map { $0 + "." + name } ?? name)
        typeStack.append(name)
        pathStack.append(typePath)
        protocolStack.append(isProtocol)
        structStack.append(isStruct)
        extensionStack.append(isExtension)
        let open = modifiers.contains { ["public", "open", "package"].contains($0.name.text) }
        openStack.append(open && (isExtension || openStack.last ?? true))
        if declares { funcStack.last?.localTypes.insert(name) }
        if declares { facts.typeNames.insert(name) }
        for t in inheritance?.inheritedTypes ?? [] {
            facts.conforms[typePath, default: []].insert(Syntactic.simpleName(t.type))
        }
    }

    private func leave() {
        typeStack.removeLast()
        pathStack.removeLast()
        protocolStack.removeLast()
        structStack.removeLast()
        extensionStack.removeLast()
        openStack.removeLast()
    }

    override func visit(_ n: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: n.name.text, inheritance: n.inheritanceClause, modifiers: n.modifiers, isStruct: true)
        noteTypeAttributes(n.name.text, n.attributes)
        return .visitChildren
    }
    override func visitPost(_ n: StructDeclSyntax) { leave() }
    override func visit(_ n: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: n.name.text, inheritance: n.inheritanceClause, modifiers: n.modifiers)
        noteTypeAttributes(n.name.text, n.attributes)
        return .visitChildren
    }
    override func visitPost(_ n: ClassDeclSyntax) { leave() }
    override func visit(_ n: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: n.name.text, inheritance: n.inheritanceClause, modifiers: n.modifiers)
        noteTypeAttributes(n.name.text, n.attributes)
        return .visitChildren
    }
    override func visitPost(_ n: ActorDeclSyntax) { leave() }
    override func visit(_ n: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: n.name.text, inheritance: n.inheritanceClause, modifiers: n.modifiers)
        noteTypeAttributes(n.name.text, n.attributes)
        return .visitChildren
    }
    override func visitPost(_ n: EnumDeclSyntax) { leave() }
    override func visit(_ n: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
        if n.modifiers.contains(where: { ["public", "open", "package"].contains($0.name.text) }) {
            if dependency {
                facts.dependencyProtocols.insert(n.name.text)
            } else {
                facts.publicProtocols.insert(n.name.text)
            }
        }
        enter(
            name: n.name.text, inheritance: n.inheritanceClause, isProtocol: true, modifiers: n.modifiers)
        return .visitChildren
    }
    override func visitPost(_ n: ProtocolDeclSyntax) { leave() }
    override func visit(_ n: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(
            name: Syntactic.simpleName(n.extendedType), inheritance: n.inheritanceClause, declares: false,
            writtenPath: pathStack.isEmpty ? Syntactic.typePath(n.extendedType) : nil, modifiers: n.modifiers,
            isExtension: true)
        return .visitChildren
    }
    override func visitPost(_ n: ExtensionDeclSyntax) { leave() }

    override func visit(_ n: GenericParameterSyntax) -> SyntaxVisitorContinueKind {
        facts.typeParameterNames.insert(n.name.text)
        return .visitChildren
    }

    override func visit(_ n: AssociatedTypeDeclSyntax) -> SyntaxVisitorContinueKind {
        facts.typeParameterNames.insert(n.name.text)
        return .visitChildren
    }

    override func visit(_ n: TypeAliasDeclSyntax) -> SyntaxVisitorContinueKind {
        facts.typeParameterNames.insert(n.name.text)
        if Syntactic.isFunctionType(n.initializer.value) { facts.funcAliases.insert(n.name.text) }
        return .visitChildren
    }

    override func visit(_ n: IfConfigClauseSyntax) -> SyntaxVisitorContinueKind {
        let s = converter.location(for: n.positionAfterSkippingLeadingTrivia)
        let e = converter.location(for: n.endPositionBeforeTrailingTrivia)
        facts.conditionalRegions.append(
            SourceRegion(file: path, start: (s.line, s.column), end: (e.line, e.column)))
        return .visitChildren
    }

    override func visit(_ n: EnumCaseElementSyntax) -> SyntaxVisitorContinueKind {
        facts.enumCases.insert(n.name.text)
        return .skipChildren
    }

    private func noteTypeAttributes(_ name: String, _ attrs: AttributeListSyntax) {
        for a in Syntactic.attributeNames(attrs) {
            if a == "propertyWrapper" { facts.wrapperTypes.insert(name) }
            if a == "resultBuilder" { facts.builderTypes.insert(name) }
        }
    }

    // MARK: nodes

    static let sanctuaryAttributes: Set<String> = [
        "Pure", "Sanctuary.Pure", "Effects", "Sanctuary.Effects",
    ]

    override func visit(_ n: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        let clause = n.signature.parameterClause
        begin(
            NodeSpec(
                name: n.name.text, kind: .function, loc: loc(n.name), hasBody: n.body != nil,
                params: richParams(clause, unlabeled: Syntactic.isOperatorName(n.name.text)),
                paramNames: Syntactic.paramNames(clause), attrs: [n.attributes],
                closureParams: Syntactic.closureParams(clause).0,
                aliasParams: Syntactic.closureParams(clause).1,
                paramBuilders: Syntactic.builderParams(clause),
                isStatic: n.modifiers.contains { $0.name.text == "static" || $0.name.text == "class" }))
        noteFunctionAccess(n)
        return .visitChildren
    }
    override func visitPost(_ n: FunctionDeclSyntax) { funcStack.removeLast() }

    override func visit(_ n: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        let clause = n.signature.parameterClause
        begin(
            NodeSpec(
                name: "init", kind: .initializer, loc: loc(n.initKeyword), hasBody: n.body != nil,
                params: richParams(clause), paramNames: Syntactic.paramNames(clause),
                attrs: [n.attributes], closureParams: Syntactic.closureParams(clause).0,
                aliasParams: Syntactic.closureParams(clause).1,
                paramBuilders: Syntactic.builderParams(clause)))
        noteInitializerAccess(n)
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

    override func visit(_ n: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
        guard funcStack.isEmpty, let id = n.pattern.as(IdentifierPatternSyntax.self),
            let decl = n.parent?.parent?.as(VariableDeclSyntax.self)
        else {
            noteLocalClosure(n)
            scopes.append((nil, false))
            return .visitChildren
        }
        let wrappers = Syntactic.attributeNames(decl.attributes)
        if !wrappers.isEmpty {
            facts.wrappedProps.append(
                WrappedProp(
                    owner: typeStack.last, name: id.identifier.text, attributes: wrappers, loc: loc(id)))
        }
        noteStoredProperty(
            n, id: id, decl: decl, wrapped: wrappers.contains { !Self.plainAttributes.contains($0) })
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
        // A task-local is scoped to a task, not shared: it is not a mutable global.
        let taskLocal = Syntactic.attributeNames(n.attributes).contains("TaskLocal")
        if funcStack.isEmpty, nested == 0, !taskLocal, isStatic || typeStack.isEmpty {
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

    static func isStored(_ block: AccessorBlockSyntax?) -> Bool {
        guard let block else { return true }
        switch block.accessors {
        case .getter: return false
        case .accessors(let list):
            return list.contains { ["willSet", "didSet"].contains($0.accessorSpecifier.text) }
        }
    }

    override func visit(_ n: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        nested += 1
        noteClosureLiteral(n)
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
        funcStack.last?.shadowing.insert(n.identifier.text)
        return .visitChildren
    }
    override func visit(_ n: ClosureParameterSyntax) -> SyntaxVisitorContinueKind {
        funcStack.last?.locals.insert((n.secondName ?? n.firstName).text)
        if let t = n.type, Syntactic.isFunctionType(t) {
            funcStack.last?.closureParams.insert((n.secondName ?? n.firstName).text)
        }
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
                noteAssignment(target: items[i - 1], items: items, at: i)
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
        if Syntactic.inIfConfigCondition(n) { return .skipChildren }
        if let m = n.parent?.as(MemberAccessExprSyntax.self), m.declName.id == n.id { return .visitChildren }
        guard let f = funcStack.last else { return .visitChildren }
        let name = n.baseName.text
        f.identRefs.append((name, loc(n)))
        if !Syntactic.isCallee(n), !Syntactic.inAttribute(n), Syntactic.isValuePosition(n) {
            addValueRef(n, name: name, in: f)
        }
        if !Syntactic.isCallee(n), n.argumentNames == nil, !Syntactic.inAttribute(n) {
            f.propRefs.append(
                PropRef(
                    loc: loc(n), name: name, qualifier: nil, access: writes[n.id] ?? .read, display: name,
                    labels: nil, bare: true))
        }
        return .visitChildren
    }

    override func visit(_ n: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        if Syntactic.inIfConfigCondition(n) { return .skipChildren }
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
                    display: display, valueRef: Syntactic.isValuePosition(n),
                    refLabels: n.declName.argumentNames.map { Array($0.arguments.map { $0.name.text }) }))
            f.propRefs.append(
                PropRef(
                    loc: loc(n.declName), name: name, qualifier: q, access: writes[n.id] ?? .read,
                    display: display, labels: nil))
        }
        return .visitChildren
    }

    /// `\.name` reads the property: its getter runs wherever the key path is applied. The key path is
    /// charged here, where it is written, as a function value is.
    override func visit(_ n: KeyPathExprSyntax) -> SyntaxVisitorContinueKind {
        guard let f = funcStack.last else { return .visitChildren }
        var root = n.root.map { Syntactic.simpleName($0) }
        for c in n.components {
            if let p = c.component.as(KeyPathPropertyComponentSyntax.self) {
                let name = p.declName.baseName.text
                f.propRefs.append(
                    PropRef(
                        loc: loc(p), name: name, qualifier: root, access: .read, display: "\\.\(name)",
                        labels: nil))
            } else if c.component.is(KeyPathSubscriptComponentSyntax.self) {
                f.propRefs.append(
                    PropRef(
                        loc: loc(c), name: "subscript", qualifier: nil, access: .read,
                        display: "\\.subscript",
                        labels: ["_"]))
            }
            root = nil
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

    override func visit(_ n: ExpressionSegmentSyntax) -> SyntaxVisitorContinueKind {
        if let f = funcStack.last { addCallback(.description, "string interpolation", at: n, in: f) }
        return .visitChildren
    }

    /// A dictionary literal hashes its keys.
    override func visit(_ n: DictionaryExprSyntax) -> SyntaxVisitorContinueKind {
        if let f = funcStack.last { addCallback(.hashing, "dictionary literal", at: n, in: f) }
        return .visitChildren
    }

    /// `for await x in s` runs `s.makeAsyncIterator()` and `iterator.next()`, which the syntax does not show.
    /// A source conformance's methods are candidates; the standard library's are pure.
    override func visit(_ n: ForStmtSyntax) -> SyntaxVisitorContinueKind {
        guard let f = funcStack.last else { return .visitChildren }
        guard n.awaitKeyword != nil else {
            addCallback(.iteration, "for in (makeIterator(), next())", at: n.inKeyword, in: f)
            return .visitChildren
        }
        for name in ["makeAsyncIterator", "next"] {
            f.calls.append(
                CallSite(
                    loc: loc(n.inKeyword), kind: .member, qualifier: nil, name: name, labels: [],
                    display: "for await (\(name)())", sourceOnly: true))
        }
        return .visitChildren
    }

    override func visit(_ n: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        if Syntactic.inIfConfigCondition(n) { return .skipChildren }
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
}
