import SwiftParser
import SwiftSyntax

/// One pass over a parsed file: declarations, call sites, annotations and
/// mutable-global declarations. No semantic information is available.
final class Collector: SyntaxAnyVisitor {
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
    var accessorPushed: [Bool] = []
    let defaultPure: Bool
    /// The file belongs to a dependency package.
    let dependency: Bool
    /// Depth of closures, blocks and accessors: declarations inside are locals, never globals.
    var nested = 0
    /// Closure literals around the current node, inside its function.
    var closureDepth = 0
    var depths: [Int] = []
    /// Expressions that are assignment targets or `inout` arguments.
    var writes: [SyntaxIdentifier: Access] = [:]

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

    override func visitAny(_ node: Syntax) -> SyntaxVisitorContinueKind {
        noteUnmodelled(node)
        return .visitChildren
    }

    func loc(_ node: some SyntaxProtocol) -> SourceLoc {
        let l = converter.location(for: node.positionAfterSkippingLeadingTrivia)
        return SourceLoc(file: path, line: l.line, column: l.column)
    }

    // MARK: types

    /// The member being declared is `open`: its accessors can be overridden in other modules.
    var ownerIsOpen = false

    override func visit(_ n: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: n.name.text, inheritance: n.inheritanceClause, modifiers: n.modifiers, isStruct: true)
        noteTypeAttributes(n.name.text, n.attributes)
        return .visitChildren
    }
    override func visitPost(_ n: StructDeclSyntax) { leave() }
    override func visit(_ n: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        facts.referenceTypes.insert(n.name.text)
        enter(name: n.name.text, inheritance: n.inheritanceClause, modifiers: n.modifiers)
        noteTypeAttributes(n.name.text, n.attributes)
        return .visitChildren
    }
    override func visitPost(_ n: ClassDeclSyntax) { leave() }
    override func visit(_ n: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        facts.referenceTypes.insert(n.name.text)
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
        facts.protocolNames.insert(n.name.text)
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
        facts.typeAliases[n.name.text] = n.initializer.value.trimmedDescription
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
        noteEnumCase(n)
        return .skipChildren
    }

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
        opened(n, clause: clause, modifiers: n.modifiers, result: n.signature.returnClause?.type)
        return .visitChildren
    }
    override func visitPost(_ n: FunctionDeclSyntax) { closed() }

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
        opened(n, clause: clause, modifiers: n.modifiers, result: nil)
        return .visitChildren
    }
    override func visitPost(_ n: InitializerDeclSyntax) { closed() }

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
            if let decl = n.parent?.parent?.as(VariableDeclSyntax.self) { noteBinding(n, in: decl) }
            scopes.append((nil, false))
            return .visitChildren
        }
        noteBinding(n, in: decl)
        let wrappers = Syntactic.attributeNames(decl.attributes)
        if !wrappers.isEmpty {
            facts.wrappedProps.append(
                WrappedProp(
                    owner: typeStack.last, name: id.identifier.text, attributes: wrappers,
                    attributeLocs: decl.attributes.compactMap { $0.as(AttributeSyntax.self) }
                        .map { loc($0.attributeName) }, loc: loc(id)))
        }
        noteStoredProperty(
            n, id: id, decl: decl, wrapped: wrappers.contains { !Self.plainAttributes.contains($0) })
        let mods = decl.modifiers.map(\.name.text)
        let global = mods.contains("static") || mods.contains("class") || typeStack.isEmpty
        let owner = Owner(
            name: id.identifier.text, params: [], paramNames: [], attrs: decl.attributes,
            runsOnRead: global || mods.contains("lazy"), at: loc(id))
        openScope(owner, block: n.accessorBlock, initializer: n.initializer != nil, at: id)
        noteOwner(modifiers: decl.modifiers, of: n)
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
            at: loc(n.subscriptKeyword), closureParams: Syntactic.closureParams(clause).0,
            aliasParams: Syntactic.closureParams(clause).1)
        openScope(owner, block: n.accessorBlock, initializer: false, at: n.subscriptKeyword)
        noteOwner(modifiers: n.modifiers, of: n)
        return .visitChildren
    }
    override func visitPost(_ n: SubscriptDeclSyntax) { closeScope() }

    override func visit(_ n: AccessorDeclSyntax) -> SyntaxVisitorContinueKind {
        nested += 1
        var pushed = false
        let word = n.accessorSpecifier.text
        if n.body != nil, let owner = scopes.last?.owner {
            var spec = accessorSpec(owner, specifier: word, at: loc(n.accessorSpecifier))
            spec.attrs = [owner.attrs, n.attributes]
            if let p = n.parameters?.name.text { spec.paramNames.append(p) }
            begin(spec)
            pushed = true
        }
        accessorPushed.append(pushed)
        if pushed, let f = funcStack.last {
            f.region = region(of: n)
            let words = n.modifiers.map(\.name.text)
            f.isMutating = words.contains("mutating") || (f.kind != .getter && !words.contains("nonmutating"))
            f.isOpenMember = ownerIsOpen
            if !Self.accessors.contains(word) { noteUnknown("accessor '\(word)'", at: n, in: f) }
        }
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
        noteStateVars(n)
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

    override func visit(_ n: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        nested += 1
        closureDepth += 1
        noteClosureLiteral(n)
        return .visitChildren
    }
    override func visitPost(_ n: ClosureExprSyntax) {
        nested -= 1
        closureDepth -= 1
    }
    override func visit(_ n: CodeBlockSyntax) -> SyntaxVisitorContinueKind {
        nested += 1
        return .visitChildren
    }
    override func visitPost(_ n: CodeBlockSyntax) { nested -= 1 }

    override func visit(_ n: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
        funcStack.last?.locals.insert(n.identifier.text)
        funcStack.last?.shadowing.insert(n.identifier.text)
        noteValueBinding(n)
        return .visitChildren
    }
    override func visit(_ n: ClosureCaptureSyntax) -> SyntaxVisitorContinueKind {
        noteCaptures(n)
        return .visitChildren
    }
    override func visit(_ n: ClosureParameterSyntax) -> SyntaxVisitorContinueKind {
        funcStack.last?.locals.insert((n.secondName ?? n.firstName).text)
        bind(n.secondName ?? n.firstName, .unseen)
        if let t = n.type, Syntactic.isFunctionType(t) {
            funcStack.last?.closureParams.insert((n.secondName ?? n.firstName).text)
        }
        return .visitChildren
    }
    override func visit(_ n: ClosureShorthandParameterSyntax) -> SyntaxVisitorContinueKind {
        funcStack.last?.locals.insert(n.name.text)
        bind(n.name, .unseen)
        return .visitChildren
    }

    // MARK: references and calls

    override func visit(_ n: SequenceExprSyntax) -> SyntaxVisitorContinueKind { sequence(n) }

    override func visit(_ n: InOutExprSyntax) -> SyntaxVisitorContinueKind {
        writes[n.expression.id] = .readWrite
        noteReferenceWrite(n.expression)
        return .visitChildren
    }

    override func visit(_ n: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind { reference(n) }

    override func visit(_ n: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind { member(n) }

    /// `\.name` reads the property: its getter runs wherever the key path is applied. The key path is
    /// charged here, where it is written, as a function value is.
    override func visit(_ n: KeyPathExprSyntax) -> SyntaxVisitorContinueKind { keyPath(n) }

    override func visit(_ n: SubscriptCallExprSyntax) -> SyntaxVisitorContinueKind { subscriptCall(n) }

    /// `(low: Int, high: Int)` and `(low: 1, high: 2)`: reading a tuple element runs nothing.
    override func visit(_ n: TupleTypeElementSyntax) -> SyntaxVisitorContinueKind {
        if let name = n.firstName { facts.memberNames.insert(name.text) }
        return .visitChildren
    }
    override func visit(_ n: LabeledExprSyntax) -> SyntaxVisitorContinueKind {
        if let label = n.label, n.parent?.parent?.is(TupleExprSyntax.self) == true {
            facts.memberNames.insert(label.text)
        }
        return .visitChildren
    }

    /// Named captures (`(?<year>...)`) are elements of the match's output tuple.
    override func visit(_ n: RegexLiteralExprSyntax) -> SyntaxVisitorContinueKind {
        for part in n.regex.text.split(separator: "(?<").dropFirst() {
            let name = part.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            if !name.isEmpty { facts.memberNames.insert(String(name)) }
        }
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
        if let f = funcStack.last {
            addCallback(.description, "string interpolation", at: n, in: f)
            for e in n.expressions { f.orderedUses.append((Syntactic.shape(e.expression), loc(e))) }
            addImplicitCall(
                "appendInterpolation", n.expressions.map { $0.label?.text ?? "_" }, "string interpolation",
                at: n,
                in: f)
        }
        return .visitChildren
    }

    /// `@attached(member) macro Name()`: the roles say what kind of code the macro may write.
    override func visit(_ n: MacroDeclSyntax) -> SyntaxVisitorContinueKind {
        noteRoles(of: n)
        return .skipChildren
    }

    override func visit(_ n: MacroExpansionExprSyntax) -> SyntaxVisitorContinueKind {
        noteSelector(n)
        noteMacro(n.macroName, at: n)
        return .visitChildren
    }

    override func visit(_ n: MacroExpansionDeclSyntax) -> SyntaxVisitorContinueKind {
        noteMacro(n.macroName, at: n)
        return .visitChildren
    }

    /// `x as! () -> Int` finds a function in a value that did not say it holds one.
    override func visit(_ n: UnresolvedAsExprSyntax) -> SyntaxVisitorContinueKind {
        noteCast(n)
        return .visitChildren
    }

    /// `case pattern:` compares with `~=`.
    override func visit(_ n: ExpressionPatternSyntax) -> SyntaxVisitorContinueKind {
        noteCasePattern(n.expression)
        if let f = funcStack.last {
            f.calls.append(
                CallSite(
                    loc: loc(n), kind: .op, qualifier: nil, name: "~=", labels: ["_", "_"], display: "~=",
                    sourceOnly: true, args: [value(n.expression)]))
        }
        return .visitChildren
    }

    /// `if let x = e`: `x` has the type of `e` and cannot be assigned to.
    override func visit(_ n: OptionalBindingConditionSyntax) -> SyntaxVisitorContinueKind {
        if let f = funcStack.last, let id = n.pattern.as(IdentifierPatternSyntax.self) {
            let name = id.identifier.text
            f.bindings[name, default: []].append(
                n.initializer.map { Syntactic.shape($0.value) } ?? .name(name))
            if n.bindingSpecifier.tokenKind == .keyword(.let) { f.constants.insert(name) }
        }
        return .visitChildren
    }

    private func literal(_ label: String, at n: some SyntaxProtocol) -> SyntaxVisitorContinueKind {
        if let f = funcStack.last { addImplicitCall("init", [label], "literal", at: n, in: f) }
        return .visitChildren
    }
    override func visit(_ n: IntegerLiteralExprSyntax) -> SyntaxVisitorContinueKind {
        literal("integerLiteral", at: n)
    }
    override func visit(_ n: FloatLiteralExprSyntax) -> SyntaxVisitorContinueKind {
        literal("floatLiteral", at: n)
    }
    override func visit(_ n: BooleanLiteralExprSyntax) -> SyntaxVisitorContinueKind {
        literal("booleanLiteral", at: n)
    }
    override func visit(_ n: NilLiteralExprSyntax) -> SyntaxVisitorContinueKind {
        literal("nilLiteral", at: n)
    }
    override func visit(_ n: ArrayExprSyntax) -> SyntaxVisitorContinueKind {
        // The literal may be a set, which hashes its elements.
        if let f = funcStack.last { addCallback(.hashing, "array literal", at: n, in: f) }
        return literal("arrayLiteral", at: n)
    }
    override func visit(_ n: StringLiteralExprSyntax) -> SyntaxVisitorContinueKind {
        literal(n.segments.count > 1 ? "stringInterpolation" : "stringLiteral", at: n)
    }

    /// A dictionary literal hashes its keys.
    override func visit(_ n: DictionaryExprSyntax) -> SyntaxVisitorContinueKind {
        if let f = funcStack.last { addCallback(.hashing, "dictionary literal", at: n, in: f) }
        return literal("dictionaryLiteral", at: n)
    }

    /// `for await x in s` runs `s.makeAsyncIterator()` and `iterator.next()`, which the syntax does not show.
    /// A source conformance's methods are candidates; the standard library's are pure.
    override func visit(_ n: ForStmtSyntax) -> SyntaxVisitorContinueKind {
        guard let f = funcStack.last else { return .visitChildren }
        noteLoop(n, in: f)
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
        if let f = funcStack.last {
            record(call: n, in: f)
            noteTaskGroup(n, in: f)
            noteOrder(of: n)
            noteLentContainer(n)
            noteLabels(n)
            noteMessage(n)
        }
        return .visitChildren
    }
}
