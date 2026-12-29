import SwiftSyntax

/// Node creation for `Collector`: functions, accessors and property scopes.
extension Collector {
    func begin(_ spec: NodeSpec) {
        let isReq =
            protocolStack.last == true && !spec.hasBody
            && (spec.kind == .function || spec.kind == .initializer)
        let f = FuncInfo(
            id: nextID, name: spec.name, typeName: typeStack.last, kind: isReq ? .requirement : spec.kind,
            params: spec.params, loc: spec.loc, hasBody: spec.hasBody)
        f.typePath = pathStack.last
        nextID += 1
        f.isStatic = spec.isStatic
        f.locals.formUnion(spec.paramNames)
        f.paramNames = spec.paramNames
        f.closureParams = spec.closureParams
        f.aliasParams = spec.aliasParams
        f.paramBuilders = spec.paramBuilders
        f.attributes = spec.attrs.flatMap { list in
            list.compactMap { $0.as(AttributeSyntax.self) }
                .map { (Syntactic.simpleName($0.attributeName), loc($0.attributeName)) }
        }
        f.builders = Set(spec.attrs.flatMap { Syntactic.attributeNames($0) })
        f.accessorName = spec.accessor
        f.runsOnRead = spec.runsOnRead
        f.ownerLoc = spec.ownerLoc
        for list in spec.attrs { parseAnnotations(list, into: f) }
        if f.kind == .propertyRequirement { f.hasBody = false }
        if f.declared == nil, defaultPure, f.hasBody {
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

    func accessorSpec(_ owner: Owner, specifier: String, at here: SourceLoc) -> NodeSpec? {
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
    func openScope(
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
        case .accessors(let list) where protocolStack.last == true:
            let settable = list.contains { $0.accessorSpecifier.text == "set" }
            begin(owner.spec(.propertyRequirement, accessor: settable ? "get set" : "get", at: here))
            funcStack.removeLast()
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

    func closeScope() {
        if scopes.removeLast().pushed { funcStack.removeLast() }
    }
}
