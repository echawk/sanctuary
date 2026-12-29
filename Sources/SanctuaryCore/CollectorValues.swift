import SwiftSyntax

/// What `StoredClosures.swift` needs to see every value a stored closure property may hold: the property
/// declarations, each assignment, each argument and each default value, as written.
extension Collector {
    func region(of node: some SyntaxProtocol) -> SourceRegion {
        let s = converter.location(for: node.positionAfterSkippingLeadingTrivia)
        let e = converter.location(for: node.endPositionBeforeTrailingTrivia)
        return SourceRegion(file: path, start: (s.line, s.column), end: (e.line, e.column))
    }

    /// The expression as a function value: a closure literal, `nil`, a name or member reference, a choice between
    /// values, something taken out of a container, or anything else.
    func value(_ e: ExprSyntax) -> ValueExpr {
        if let x = Syntactic.passedThrough(e) { return value(x) }
        var out = ValueExpr(
            kind: .other, region: region(of: e), shape: Syntactic.shape(e), scope: funcStack.last?.id)
        if e.is(ClosureExprSyntax.self) {
            out.kind = .closure
        } else if e.is(NilLiteralExprSyntax.self) {
            out.kind = .nilLiteral
        } else if let d = e.as(DeclReferenceExprSyntax.self) {
            (out.kind, out.nameLoc) = (.name, loc(d))
        } else if let m = e.as(MemberAccessExprSyntax.self) {
            (out.kind, out.nameLoc) = (.name, loc(m.declName))
            if let base = m.base, ["first", "last"].contains(m.declName.baseName.text) {
                out.parts = [value(base)]
            }
        } else if let list = e.as(ArrayExprSyntax.self) {
            (out.kind, out.parts) = (.either, list.elements.map { value($0.expression) })
        } else if let d = e.as(DictionaryExprSyntax.self), case .elements(let list) = d.content {
            (out.kind, out.parts) = (.either, list.map { value($0.value) })
        } else if e.is(DictionaryExprSyntax.self) {
            out.kind = .either
        } else if let s = e.as(SubscriptCallExprSyntax.self) {
            (out.kind, out.parts) = (.element, [value(s.calledExpression)])
        } else if let s = e.as(SequenceExprSyntax.self) {
            var v = Syntactic.folded(Array(s.elements), value)
            (v.shape, v.region) = (out.shape, out.region)
            return v
        } else if let c = e.as(FunctionCallExprSyntax.self), let v = callValue(c) {
            return v
        }
        return out
    }

    /// `Mutex(f)` holds `f`; `lock.withLock { $0 }` and `fs.removeLast()` are what the container holds, and
    /// `lock.withLock { $0.f }` is the property `f`.
    private func callValue(_ c: FunctionCallExprSyntax) -> ValueExpr? {
        let callee = Syntactic.unwrappedCallee(c)
        if let d = callee.as(DeclReferenceExprSyntax.self),
            ContainerMembers.holders.contains(d.baseName.text),
            c.arguments.count == 1, let arg = c.arguments.first, c.trailingClosure == nil
        {
            return value(arg.expression)
        }
        guard let m = callee.as(MemberAccessExprSyntax.self), let base = m.base else { return nil }
        let name = m.declName.baseName.text
        if ContainerMembers.removing.contains(name) { return ValueExpr(elementOf: value(base)) }
        guard ContainerMembers.locking.contains(name), let body = Syntactic.onlyClosure(c),
            body.statements.count == 1, let only = body.statements.first?.item.as(ExprSyntax.self)
        else { return nil }
        let given = OrderFreedom.parameterNames(body).first ?? "$0"
        let result = Syntactic.passedThrough(only) ?? only
        if result.as(DeclReferenceExprSyntax.self)?.baseName.text == given {
            return ValueExpr(elementOf: value(base))
        }
        return value(result)
    }

    func richParams(_ clause: FunctionParameterClauseSyntax, unlabeled: Bool = false) -> [ParamInfo] {
        var out = Syntactic.paramInfos(clause, unlabeled: unlabeled)
        for (i, p) in clause.parameters.enumerated() {
            out[i].defaultValue = p.defaultValue.map { value($0.value) }
            out[i].nameLoc = loc(p.secondName ?? p.firstName)
            out[i].type = p.type.trimmedDescription
        }
        return out
    }

    /// The argument expressions of a call, parallel to `Syntactic.callLabels`.
    func callArgs(_ n: FunctionCallExprSyntax) -> [ValueExpr] {
        var out = n.arguments.map { value($0.expression) }
        if let t = n.trailingClosure { out.append(value(ExprSyntax(t))) }
        for t in n.additionalTrailingClosures { out.append(value(ExprSyntax(t.closure))) }
        return out
    }

    /// Whether an initialiser can be called from outside the analysed sources: it is `public`, `open` or `package`
    /// (or a member of an extension that is), in a type that is.
    func noteInitializerAccess(_ n: InitializerDeclSyntax) {
        guard let f = funcStack.last, f.kind == .initializer || f.kind == .requirement else { return }
        noteAccess(n.modifiers, of: f)
        if structStack.last == true, extensionStack.last == false, let p = pathStack.last {
            facts.structsWithInit.insert("\(path)#\(p)")
        }
    }

    /// Whether a function can be called from outside the analysed sources (same rule as an initialiser).
    func noteFunctionAccess(_ n: FunctionDeclSyntax) {
        guard let f = funcStack.last, f.kind == .function || f.kind == .requirement else { return }
        noteAccess(n.modifiers, of: f)
    }

    private func noteAccess(_ modifiers: DeclModifierListSyntax, of f: FuncInfo) {
        let access = modifiers.filter { $0.detail == nil }.map(\.name.text)
        let explicit = access.first {
            ["public", "open", "package", "internal", "fileprivate", "private"].contains($0)
        }
        let inheritedOpen = openStack.last ?? false
        if let explicit {
            f.isOpenInit = ["public", "open", "package"].contains(explicit) && (openStack.last ?? true)
        } else {
            f.isOpenInit = extensionStack.last == true && inheritedOpen
        }
    }

    func noteStoredProperty(
        _ n: PatternBindingSyntax, id: IdentifierPatternSyntax, decl: VariableDeclSyntax, wrapped: Bool
    ) {
        guard protocolStack.last != true else { return }
        let typePath = pathStack.last ?? ""
        let mods = decl.modifiers
        let access = mods.filter { $0.detail == nil }.map(\.name.text)
        let words = ["public", "open", "package"]
        let explicit = access.first { (words + ["internal", "fileprivate", "private"]).contains($0) }
        let around = openStack.last ?? true
        var visible = explicit.map { !(words.contains($0) && around) }
        if let setter = mods.first(where: { $0.detail?.detail.text == "set" }) {
            visible = !words.contains(setter.name.text) || !around
        }
        facts.storedProps.append(
            StoredProp(
                name: id.identifier.text, nameLoc: loc(id), typePath: typePath,
                inStruct: structStack.last == true && extensionStack.last == false,
                isLet: decl.bindingSpecifier.tokenKind == .keyword(.let),
                isStatic: mods.contains { $0.name.text == "static" || $0.name.text == "class" },
                plain: !wrapped && Self.isStored(n.accessorBlock)
                    && !mods.contains { $0.name.text == "lazy" },
                writesVisible: visible ?? !(extensionStack.last == true && around),
                typeText: n.typeAnnotation?.type.trimmedDescription,
                initializer: n.initializer.map { value($0.value) }))
    }

    /// Attributes that do not wrap a property's storage; any other attribute may be a property wrapper.
    static let plainAttributes: Set<String> = [
        "usableFromInline", "inlinable", "available", "objc", "nonobjc", "preconcurrency", "_spi",
        "_alwaysEmitIntoClient", "MainActor", "Sendable", "NSCopying", "IBOutlet", "IBInspectable",
        "NSManaged",
        "ViewBuilder", "ToolbarContentBuilder", "SceneBuilder",
    ]

    /// What the mention `e` of a property, whose name is at `at`, does with the functions in it.
    func noteStorageUse(_ e: some ExprSyntaxProtocol, at name: some SyntaxProtocol) {
        let reader = StorageReader(value: value, position: { self.loc($0) })
        facts.storageUses[LocKey(loc(name))] = reader.use(of: ExprSyntax(e))
    }
}

/// How each local constant gets its value.
extension Collector {
    func bind(_ name: TokenSyntax, _ origin: ValueBinding.Origin) {
        funcStack.last?.valueBindings[name.text, default: []].append(
            ValueBinding(origin: origin, loc: loc(name)))
    }

    /// The binding of the name in `n`, by the pattern around it.
    func noteValueBinding(_ n: IdentifierPatternSyntax) {
        guard !funcStack.isEmpty else { return }
        bind(n.identifier, origin(of: n))
    }

    private func origin(of n: IdentifierPatternSyntax) -> ValueBinding.Origin {
        guard let parent = n.parent else { return .unseen }
        if let b = parent.as(PatternBindingSyntax.self), let v = b.initializer?.value,
            b.parent?.parent?.as(VariableDeclSyntax.self)?.bindingSpecifier.tokenKind == .keyword(.let)
        {
            return .value(value(v))
        }
        if let c = parent.as(OptionalBindingConditionSyntax.self),
            c.bindingSpecifier.tokenKind == .keyword(.let)
        {
            if let v = c.initializer?.value { return .value(value(v)) }
            facts.storageUses[LocKey(loc(n))] = .taken
            return .unwrapped(
                ValueExpr(
                    kind: .name, region: region(of: n), nameLoc: loc(n), shape: .name(n.identifier.text),
                    scope: funcStack.last?.id))
        }
        if let loop = parent.as(ForStmtSyntax.self), loop.awaitKeyword == nil {
            return .value(ValueExpr(elementOf: value(loop.sequence)))
        }
        return payload(of: n) ?? .unseen
    }

    /// `case .run(let f)`, `case let .run(f)`, `case .two(_, g: let g)`.
    private func payload(of n: IdentifierPatternSyntax) -> ValueBinding.Origin? {
        var outer = Syntax(n)
        if let b = n.parent?.as(ValueBindingPatternSyntax.self) {
            guard b.bindingSpecifier.tokenKind == .keyword(.let) else { return nil }
            outer = Syntax(b)
        }
        guard let arg = outer.parent?.as(PatternExprSyntax.self)?.parent?.as(LabeledExprSyntax.self),
            let list = arg.parent?.as(LabeledExprListSyntax.self), let i = list.index(of: arg),
            let call = list.parent?.as(FunctionCallExprSyntax.self),
            let m = Syntactic.unwrappedCallee(call).as(MemberAccessExprSyntax.self)
        else { return nil }
        return .payload(
            caseLoc: loc(m.declName), name: m.declName.baseName.text,
            index: list.distance(from: list.startIndex, to: i), count: list.count)
    }

    /// `case .run(let f)`, `case (.a, .b(_))`: the names stand for cases, not for values made here.
    func noteCasePattern(_ e: ExprSyntax) {
        if let m = e.as(MemberAccessExprSyntax.self) {
            facts.casePatterns.insert(LocKey(loc(m.declName)))
        } else if let c = e.as(FunctionCallExprSyntax.self) {
            noteCasePattern(c.calledExpression)
            for a in c.arguments { noteCasePattern(a.expression) }
        } else if let t = e.as(TupleExprSyntax.self) {
            for a in t.elements { noteCasePattern(a.expression) }
        } else if let o = e.as(OptionalChainingExprSyntax.self) {
            noteCasePattern(o.expression)
        }
    }

    func noteCast(_ n: UnresolvedAsExprSyntax) {
        guard let f = funcStack.last, let list = n.parent?.as(ExprListSyntax.self),
            let i = list.firstIndex(where: { $0.id == n.id }), list.index(after: i) < list.endIndex,
            let t = list[list.index(after: i)].as(TypeExprSyntax.self)
        else { return }
        // Without `?` or `!` it is a conversion the compiler has checked, or a pattern that tests the value.
        let isPattern = list.parent?.parent?.is(ExpressionPatternSyntax.self) == true
        if n.questionOrExclamationMark != nil || isPattern {
            f.casts.append((t.type.trimmedDescription, loc(n)))
        }
    }

    /// `[f = h.f]` binds like a `let`; `[f]` copies the variable of that name.
    func noteCaptures(_ n: ClosureCaptureSyntax) {
        guard !funcStack.isEmpty else { return }
        if let v = n.initializer?.value {
            bind(n.name, .value(value(v)))
        } else {
            facts.storageUses[LocKey(loc(n.name))] = .taken
        }
    }

    /// The labels of a memberwise initialiser's arguments: the index records the properties there, and nothing is read.
    func noteLabels(_ call: FunctionCallExprSyntax) {
        for a in call.arguments { if let l = a.label { facts.storageUses[LocKey(loc(l))] = StorageUse() } }
        if let d = Syntactic.unwrappedCallee(call).as(DeclReferenceExprSyntax.self),
            d.baseName.text.first?.isUppercase == true
        {
            facts.madeNames[LocKey(loc(d))] = d.baseName.text
        }
    }

    /// The closures that a call lends the elements, or the protected value, of its receiver.
    func noteLentContainer(_ call: FunctionCallExprSyntax) {
        guard let m = Syntactic.unwrappedCallee(call).as(MemberAccessExprSyntax.self), let base = m.base
        else {
            return
        }
        let name = m.declName.baseName.text
        guard ContainerMembers.elementwise.contains(name) || ContainerMembers.locking.contains(name),
            let body = Syntactic.onlyClosure(call)
        else { return }
        facts.lentContainers[LocKey(loc(body))] = value(base)
    }

    /// An enum case: its payload types, and a node for the default values, which run when a call leaves them out.
    func noteEnumCase(_ n: EnumCaseElementSyntax) {
        let params = n.parameterClause.map { Array($0.parameters) } ?? []
        facts.enumCases.insert(n.name.text)
        let payload = params.map(\.type.trimmedDescription)
        facts.payloads[typeStack.last ?? "", default: []] += payload
        facts.caseDecls[LocKey(loc(n.name))] = EnumCaseDecl(
            name: n.name.text, payload: payload, isOpen: openStack.last ?? false)
        guard params.contains(where: { $0.defaultValue != nil }) else { return }
        let labels = params.map {
            ParamInfo(label: $0.firstName?.text ?? "_", hasDefault: $0.defaultValue != nil, variadic: false)
        }
        begin(
            NodeSpec(
                name: n.name.text, kind: .function, loc: loc(n.name), hasBody: true, params: labels,
                attrs: [],
                isStatic: true))
        funcStack.last?.region = region(of: n)
        for p in params { if let d = p.defaultValue { walk(d) } }
        funcStack.removeLast()
    }
}

extension Collector {
    /// A closure literal and the names it gives its parameters.
    func noteClosureLiteral(_ n: ClosureExprSyntax) {
        var names: [String?] = []
        var anonymous = true
        switch n.signature?.parameterClause {
        case .simpleInput(let list):
            anonymous = false
            names = list.map { $0.name.text == "_" ? nil : $0.name.text }
        case .parameterClause(let clause):
            anonymous = false
            names = clause.parameters.map {
                let t = ($0.secondName ?? $0.firstName).text
                return t == "_" ? nil : t
            }
        case nil: break
        }
        facts.closureLiterals.append(
            ClosureLiteral(region: region(of: n), params: names, anonymous: anonymous))
    }
}
