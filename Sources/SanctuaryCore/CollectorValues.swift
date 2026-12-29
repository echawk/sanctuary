import SwiftSyntax

/// What `StoredClosures.swift` needs to see every value a stored closure property may hold: the property
/// declarations, each assignment, each argument and each default value, as written.
extension Collector {
    func region(of node: some SyntaxProtocol) -> SourceRegion {
        let s = converter.location(for: node.positionAfterSkippingLeadingTrivia)
        let e = converter.location(for: node.endPositionBeforeTrailingTrivia)
        return SourceRegion(file: path, start: (s.line, s.column), end: (e.line, e.column))
    }

    /// The expression as a function value: a closure literal, `nil`, a name or member reference, or anything else.
    func value(_ e: ExprSyntax) -> ValueExpr {
        var x = e
        while true {
            if let t = x.as(TryExprSyntax.self) {
                x = t.expression
            } else if let p = x.as(TupleExprSyntax.self), p.elements.count == 1, let el = p.elements.first,
                el.label == nil
            {
                x = el.expression
            } else {
                break
            }
        }
        var kind = ValueExpr.Kind.other
        var nameLoc: SourceLoc?
        if x.is(ClosureExprSyntax.self) {
            kind = .closure
        } else if x.is(NilLiteralExprSyntax.self) {
            kind = .nilLiteral
        } else if let d = x.as(DeclReferenceExprSyntax.self) {
            (kind, nameLoc) = (.name, loc(d))
        } else if let m = x.as(MemberAccessExprSyntax.self) {
            (kind, nameLoc) = (.name, loc(m.declName))
        }
        return ValueExpr(kind: kind, region: region(of: x), nameLoc: nameLoc, shape: Syntactic.shape(x))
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
        var inFile = access.contains("private") || access.contains("fileprivate")
        if let setter = mods.first(where: { $0.detail?.detail.text == "set" }) {
            inFile = ["private", "fileprivate"].contains(setter.name.text)
        }
        let optional =
            n.typeAnnotation.map {
                $0.type.is(OptionalTypeSyntax.self) || $0.type.is(ImplicitlyUnwrappedOptionalTypeSyntax.self)
            } ?? false
        facts.storedProps.append(
            StoredProp(
                name: id.identifier.text, nameLoc: loc(id), typePath: typePath,
                inStruct: structStack.last == true && extensionStack.last == false,
                isLet: decl.bindingSpecifier.tokenKind == .keyword(.let),
                isStatic: mods.contains { $0.name.text == "static" || $0.name.text == "class" },
                plain: !wrapped && Self.isStored(n.accessorBlock)
                    && !mods.contains { $0.name.text == "lazy" },
                writesInFile: inFile, optionalType: optional,
                initializer: n.initializer.map { value($0.value) }))
    }

    /// Attributes that do not wrap a property's storage; any other attribute may be a property wrapper.
    static let plainAttributes: Set<String> = [
        "usableFromInline", "inlinable", "available", "objc", "nonobjc", "preconcurrency", "_spi",
        "_alwaysEmitIntoClient", "MainActor", "Sendable", "NSCopying", "IBOutlet", "IBInspectable",
        "NSManaged",
        "ViewBuilder", "ToolbarContentBuilder", "SceneBuilder",
    ]

    /// `target = value`: what the left-hand name is set to. A longer sequence (`a = b ?? c`) is not a plain value.
    func noteAssignment(target: ExprSyntax, items: [ExprSyntax], at i: Int) {
        var at: SourceLoc?
        if let d = target.as(DeclReferenceExprSyntax.self) {
            at = loc(d)
        } else if let m = target.as(MemberAccessExprSyntax.self) {
            at = loc(m.declName)
        }
        guard let at, i + 1 < items.count else { return }
        var v = value(items[i + 1])
        if items.count != i + 2 { v.kind = .other }
        facts.assignments[LocKey(at)] = v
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
