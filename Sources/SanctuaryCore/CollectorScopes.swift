import SwiftSyntax

/// The helpers of the visitor: entering and leaving declarations, and what references and assignments record.
extension Collector {
    func noteOwner(modifiers: DeclModifierListSyntax, of n: some SyntaxProtocol) {
        ownerIsOpen = modifiers.contains { ["open", "dynamic"].contains($0.name.text) }
        guard scopes.last?.pushed == true, let f = funcStack.last else { return }
        f.region = region(of: n)
        f.isOpenMember = ownerIsOpen
    }

    func enter(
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
            facts.conforms[typePath, default: []].formUnion(Syntactic.namedTypes(t.type))
        }
    }

    func leave() {
        typeStack.removeLast()
        pathStack.removeLast()
        protocolStack.removeLast()
        structStack.removeLast()
        extensionStack.removeLast()
        openStack.removeLast()
    }

    func noteTypeAttributes(_ name: String, _ attrs: AttributeListSyntax) {
        for a in Syntactic.attributeNames(attrs) {
            if !KnownAttributes.onTypes.contains(a), !KnownAttributes.names.contains(a) {
                facts.macroTypes.insert(name)
            }
            if a == "propertyWrapper" { facts.wrapperTypes.insert(name) }
            if a == "resultBuilder" { facts.builderTypes.insert(name) }
            if a == "globalActor" { facts.globalActors.insert(name) }
            if a == "dynamicMemberLookup" { facts.dynamicMemberTypes.insert(name) }
        }
    }

    // MARK: nodes

    static let sanctuaryAttributes: Set<String> = [
        "Pure", "Sanctuary.Pure", "Effects", "Sanctuary.Effects",
    ]

    /// What a function or initialiser's own node needs beyond its name: its extent, parameters and modifiers.
    func opened(
        _ n: some SyntaxProtocol, clause: FunctionParameterClauseSyntax, modifiers: DeclModifierListSyntax,
        result: TypeSyntax?
    ) {
        depths.append(closureDepth)
        closureDepth = 0
        guard let f = funcStack.last else { return }
        f.region = region(of: n)
        f.result = result?.trimmedDescription
        noteParameters(clause, of: f)
        noteOverridable(modifiers, of: f)
    }

    func closed() {
        closureDepth = depths.removeLast()
        funcStack.removeLast()
    }

    static func isStored(_ block: AccessorBlockSyntax?) -> Bool {
        guard let block else { return true }
        switch block.accessors {
        case .getter: return false
        case .accessors(let list):
            return list.contains { ["willSet", "didSet"].contains($0.accessorSpecifier.text) }
        }
    }

    func sequence(_ n: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
        let items = Array(n.elements)
        noteOrderedOperands(items)
        for (i, e) in items.enumerated() where i > 0 {
            if e.is(AssignmentExprSyntax.self) {
                writes[items[i - 1].id] = .write
                noteReferenceWrite(items[i - 1])
                noteAssignment(target: items[i - 1], items: items, at: i)
            } else if let b = e.as(BinaryOperatorExprSyntax.self),
                Syntactic.compoundAssignments.contains(b.operator.text)
            {
                writes[items[i - 1].id] = .readWrite
                noteReferenceWrite(items[i - 1])
            }
        }
        return .visitChildren
    }

    func reference(_ n: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        if Syntactic.inIfConfigCondition(n) { return .skipChildren }
        if let m = n.parent?.as(MemberAccessExprSyntax.self), m.declName.id == n.id { return .visitChildren }
        guard let f = funcStack.last else { return .visitChildren }
        let name = n.baseName.text
        f.identRefs.append((name, loc(n)))
        noteCapture(n, in: f)
        noteReceiver(nil, at: n)
        if !Syntactic.isCallee(n), !Syntactic.inAttribute(n), Syntactic.isValuePosition(n) {
            addValueRef(n, name: name, in: f)
            if let to = destination(of: n) {
                f.localValueUses.append(CapturedVar(name: name, loc: loc(n), destination: to))
            }
        }
        if !Syntactic.isCallee(n), n.argumentNames == nil, !Syntactic.inAttribute(n) {
            f.propRefs.append(
                PropRef(
                    loc: loc(n), name: name, qualifier: nil, access: writes[n.id] ?? .read, display: name,
                    labels: nil, bare: true))
        }
        return .visitChildren
    }

    func member(_ n: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        if Syntactic.inIfConfigCondition(n) { return .skipChildren }
        guard let f = funcStack.last, !Syntactic.inAttribute(n) else { return .visitChildren }
        let name = n.declName.baseName.text
        let q = Syntactic.qualifierName(n.base)
        noteReceiver(n.base.map(Syntactic.shape) ?? .unknown, at: n.declName)
        if let q { f.memberRefs.append((q, name, loc(n.declName))) }
        if !Syntactic.isCallee(n) {
            // Plain property reference, e.g. `Date.now`: the catalog or a source accessor may know it.
            let display = q.map { "\($0).\(name)" } ?? ".\(name)"
            f.calls.append(
                CallSite(
                    loc: loc(n.declName), kind: .member, qualifier: q, name: name, labels: nil,
                    display: display, valueRef: Syntactic.isValuePosition(n),
                    refLabels: n.declName.argumentNames.map { Array($0.arguments.map { $0.name.text }) },
                    implicitMember: n.base == nil))
            f.propRefs.append(
                PropRef(
                    loc: loc(n.declName), name: name, qualifier: q, access: writes[n.id] ?? .read,
                    display: display, labels: nil))
        }
        return .visitChildren
    }

    func keyPath(_ n: KeyPathExprSyntax) -> SyntaxVisitorContinueKind {
        guard let f = funcStack.last else { return .visitChildren }
        let access: Access = Syntactic.readsOnly(n) ? .read : .readWrite
        var root = n.root.map { Syntactic.simpleName($0) }
        for c in n.components {
            if let p = c.component.as(KeyPathPropertyComponentSyntax.self) {
                let name = p.declName.baseName.text
                f.propRefs.append(
                    PropRef(
                        loc: loc(p), name: name, qualifier: root, access: access, display: "\\.\(name)",
                        labels: nil))
                if access != .read { facts.keyPathWrites.insert(LocKey(loc(p))) }
            } else if c.component.is(KeyPathSubscriptComponentSyntax.self) {
                f.propRefs.append(
                    PropRef(
                        loc: loc(c), name: "subscript", qualifier: nil, access: access,
                        display: "\\.subscript",
                        labels: ["_"]))
            }
            root = nil
        }
        return .visitChildren
    }

    func subscriptCall(_ n: SubscriptCallExprSyntax) -> SyntaxVisitorContinueKind {
        guard let f = funcStack.last else { return .visitChildren }
        var labels = n.arguments.map { $0.label?.text ?? "_" }
        if n.trailingClosure != nil { labels.append("*") }
        noteReceiver(Syntactic.shape(n.calledExpression), at: n.leftSquare)
        f.propRefs.append(
            PropRef(
                loc: loc(n.leftSquare), name: "subscript",
                qualifier: Syntactic.qualifierName(n.calledExpression), access: writes[n.id] ?? .read,
                display: "subscript" + Syntactic.signature(labels), labels: labels))
        return .visitChildren
    }
}
