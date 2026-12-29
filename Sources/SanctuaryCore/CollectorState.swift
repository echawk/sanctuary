import SwiftSyntax

/// Facts about state, types and closures that the effect rules for shared state and iteration order need.
extension Collector {
    // MARK: declarations

    /// The parameters of `f`: their types, and which of them can be assigned to.
    func noteParameters(_ clause: FunctionParameterClauseSyntax, of f: FuncInfo) {
        for p in clause.parameters {
            let name = (p.secondName ?? p.firstName).text
            let type = p.type.trimmedDescription
            f.bindings[name] = [.type(p.ellipsis == nil ? type : "[\(type)]")]
            if !type.hasPrefix("inout ") { f.constants.insert(name) }
            let wrappers = Syntactic.attributeNames(p.attributes).filter(Self.mayWrap)
            if Syntactic.isFunctionType(p.type) {
                f.attributes += p.attributes.compactMap { $0.as(AttributeSyntax.self) }
                    .map { (Syntactic.simpleName($0.attributeName), loc($0.attributeName)) }
            }
            // On a parameter of function type the attribute is a result builder.
            if !wrappers.isEmpty, !Syntactic.isFunctionType(p.type) {
                f.localWrappers.append(
                    WrappedProp(owner: nil, name: name, attributes: wrappers, loc: loc(p.firstName)))
            }
        }
    }

    static func mayWrap(_ attribute: String) -> Bool {
        !plainAttributes.contains(attribute) && !WrapperCatalog.notWrappers.contains(attribute)
    }

    /// A local `let` or `var`, or a stored property: what the source shows about its type.
    func noteBinding(_ n: PatternBindingSyntax, in decl: VariableDeclSyntax) {
        guard let id = n.pattern.as(IdentifierPatternSyntax.self) else { return }
        let name = id.identifier.text
        if typeStack.last != nil { facts.memberNames.insert(name) }
        var shape = n.typeAnnotation.map { ValueShape.type($0.type.trimmedDescription) }
        if shape == nil { shape = n.initializer.map { Syntactic.shape($0.value) } }
        if shape == nil, case .getter = n.accessorBlock?.accessors { shape = .unknown }
        let isLet = decl.bindingSpecifier.tokenKind == .keyword(.let)
        guard let f = funcStack.last else {
            if let shape { facts.propertyShapes[typeStack.last ?? "", default: [:]][name] = shape }
            return
        }
        f.bindings[name, default: []].append(shape ?? .unknown)
        if let call = n.initializer?.value, Syntactic.constructs(call) {
            if closureDepth == 0 { f.madeHere.insert(name) }
            f.madeAt[LocKey(loc(call))] = name
        }
        if isLet {
            f.constants.insert(name)
        } else {
            f.localVars[name] = closureDepth
        }
        let wrappers = Syntactic.attributeNames(decl.attributes).filter(Self.mayWrap)
        if !wrappers.isEmpty {
            f.localWrappers.append(WrappedProp(owner: nil, name: name, attributes: wrappers, loc: loc(id)))
        }
    }

    /// The stored `var`s of a class or actor, and the storage modifiers that make every access an effect.
    func noteStateVars(_ n: VariableDeclSyntax) {
        guard funcStack.isEmpty, let owner = typeStack.last, protocolStack.last != true else { return }
        let isStatic = n.modifiers.contains { ["static", "class"].contains($0.name.text) }
        let isVar = n.bindingSpecifier.tokenKind == .keyword(.var)
        let isUnsafe = n.modifiers.contains {
            $0.name.text == "unowned" && $0.detail?.detail.text == "unsafe"
        }
        let taskLocal = Syntactic.attributeNames(n.attributes).contains("TaskLocal")
        for b in n.bindings {
            guard let id = b.pattern.as(IdentifierPatternSyntax.self), Self.isStored(b.accessorBlock) else {
                continue
            }
            func add(_ effect: EffectName) {
                facts.stateVars.append(
                    StateVar(owner: owner, name: id.identifier.text, loc: loc(id), effect: effect))
            }
            if isUnsafe { add("unsafe") }
            if !isStatic, facts.macroTypes.contains(owner) { add("unknown") }
            if taskLocal || (isVar && !isStatic && facts.referenceTypes.contains(owner)) {
                add("sharedState")
            }
        }
    }

    /// `open` members of an `open` class can be overridden in other modules.
    func noteOverridable(_ modifiers: DeclModifierListSyntax, of f: FuncInfo) {
        let names = modifiers.map(\.name.text)
        f.isMutating = names.contains("mutating") || f.kind == .initializer
        // `dynamic` code can be replaced while the program runs, so it is as open as an `open` member.
        f.isOpenMember = (names.contains("open") && !names.contains("final")) || names.contains("dynamic")
        f.isDistributed = names.contains("distributed")
    }

    // MARK: uses

    /// Records what a member is reached through, for the rules that ask whose state it is.
    func noteReceiver(_ base: ValueShape?, at member: some SyntaxProtocol) {
        facts.receivers[LocKey(loc(member))] = Receiver(shape: base, depth: closureDepth)
    }

    /// A write whose target is reached through a name that cannot be assigned to goes through a reference:
    /// `b.v = 1` compiles for a parameter `b` only when `b` is an object (or a pointer).
    func noteReferenceWrite(_ target: ExprSyntax) {
        guard let f = funcStack.last else { return }
        let shape = Syntactic.shape(target)
        switch shape {
        case .member, .element: break
        default: return
        }
        guard let root = shape.root else { return }
        let constant =
            root == "self"
            ? !f.isMutating && f.parent == nil : f.constants.contains(root) && f.localVars[root] == nil
        guard constant else { return }
        f.referenceWrites.append((target.trimmedDescription, loc(target), shape, closureDepth))
    }

    /// A `var` of the enclosing function used inside a closure (or local function) that may run later.
    func noteCapture(_ n: DeclReferenceExprSyntax, in f: FuncInfo) {
        let name = n.baseName.text
        if let depth = f.localVars[name] {
            guard depth < closureDepth, !isCaptureListItem(n) else { return }
            for closure in enclosingClosures(of: n, count: closureDepth - depth) {
                guard !capturesByValue(name, closure), let to = destination(of: closure) else { continue }
                f.capturedVars.append(CapturedVar(name: name, loc: loc(n), destination: to))
                return
            }
            return
        }
        // A local function that uses a `var` of the body around it: it matters when the function is a value.
        if !f.locals.contains(name), let outer = f.parent, outer.localVars[name] != nil {
            outer.capturingLocals.insert(f.name)
        }
    }

    private func isCaptureListItem(_ n: DeclReferenceExprSyntax) -> Bool {
        n.parent?.is(ClosureCaptureSyntax.self) == true
            || n.parent?.is(InitializerClauseSyntax.self) == true
                && n.parent?.parent?.is(ClosureCaptureSyntax.self) == true
    }

    private func enclosingClosures(of n: some SyntaxProtocol, count: Int) -> [ClosureExprSyntax] {
        var out: [ClosureExprSyntax] = []
        var p = n.parent
        while let x = p, out.count < count {
            if let c = x.as(ClosureExprSyntax.self) { out.append(c) }
            p = x.parent
        }
        return out
    }

    private func capturesByValue(_ name: String, _ closure: ClosureExprSyntax) -> Bool {
        closure.signature?.capture?.items.contains { $0.name.text == name } ?? false
    }

    /// Where a closure (or a function used as a value) goes; nil when it runs in place.
    func destination(of value: some ExprSyntaxProtocol) -> CapturedVar.Destination? {
        guard let parent = value.parent else { return .stored }
        if let call = parent.as(FunctionCallExprSyntax.self) {
            if call.calledExpression.id == value.id { return nil }
            return .argument(
                callee: Self.calleeName(call), label: nil, index: call.arguments.count)
        }
        if let t = parent.as(TupleExprSyntax.self), t.elements.count == 1 { return destination(of: t) }
        if let more = parent.as(MultipleTrailingClosureElementSyntax.self),
            let call = more.parent?.parent?.as(FunctionCallExprSyntax.self)
        {
            return .argument(callee: Self.calleeName(call), label: more.label.text, index: -1)
        }
        if let arg = parent.as(LabeledExprSyntax.self), let list = arg.parent?.as(LabeledExprListSyntax.self),
            let call = list.parent?.as(FunctionCallExprSyntax.self)
        {
            let index = list.firstIndex(of: arg).map { list.distance(from: list.startIndex, to: $0) } ?? 0
            return .argument(callee: Self.calleeName(call), label: arg.label?.text ?? "_", index: index)
        }
        if let b = parent.parent?.as(PatternBindingSyntax.self), parent.is(InitializerClauseSyntax.self),
            let id = b.pattern.as(IdentifierPatternSyntax.self), !funcStack.isEmpty
        {
            // `let step = { n += 1 }`: it matters only when `step` is used as a value.
            return .local(id.identifier.text)
        }
        return .stored
    }

    /// `list + set` copies the set's elements in their order.
    func noteOrderedOperands(_ items: [ExprSyntax]) {
        guard let f = funcStack.last else { return }
        for (i, e) in items.enumerated() where i > 0 {
            guard let op = e.as(BinaryOperatorExprSyntax.self)?.operator.text, op == "+" || op == "+=" else {
                continue
            }
            for operand in [items[i - 1], i + 1 < items.count ? items[i + 1] : nil].compactMap({ $0 }) {
                let shape = Syntactic.shape(operand)
                if shape != .unknown { f.orderedUses.append((shape, loc(operand))) }
            }
        }
    }

    /// `withTaskGroup(of: Int.self) { group in ... }`: the closure's parameter is a task group.
    func noteTaskGroup(_ call: FunctionCallExprSyntax, in f: FuncInfo) {
        let callee = Self.calleeName(call)
        guard callee.hasPrefix("with"), callee.hasSuffix("TaskGroup") else { return }
        let body = call.trailingClosure ?? call.arguments.last?.expression.as(ClosureExprSyntax.self)
        guard let body else { return }
        f.bindings[OrderFreedom.parameterNames(body).first ?? "$0", default: []].append(.type("TaskGroup<_>"))
    }

    static func calleeName(_ call: FunctionCallExprSyntax) -> String {
        let callee = Syntactic.unwrappedCallee(call)
        if let d = callee.as(DeclReferenceExprSyntax.self) { return d.baseName.text }
        if let m = callee.as(MemberAccessExprSyntax.self) { return m.declName.baseName.text }
        return ""
    }
}
