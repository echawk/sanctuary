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

    /// The accessors that read, with those that lend the value to the reader (`_read`, `yielding borrow`).
    static let readers: Set<String> = [
        "get", "_read", "read", "borrow", "unsafeAddress", "addressWithOwner", "addressWithNativeOwner",
    ]
    static let writers: Set<String> = [
        "set", "_modify", "modify", "mutate", "unsafeMutableAddress", "mutableAddressWithOwner",
        "mutableAddressWithNativeOwner",
    ]

    static let accessors = readers.union(writers).union(["willSet", "didSet", "init"])

    func accessorSpec(_ owner: Owner, specifier: String, at here: SourceLoc) -> NodeSpec {
        if Self.readers.contains(specifier) { return owner.spec(.getter, accessor: "get", at: here) }
        if specifier == "willSet" || specifier == "didSet" {
            return owner.spec(.observer, accessor: specifier, at: here)
        }
        // An `init` accessor runs for the first write, in an initialiser. A word that is new here is read as a write
        // and, in `visit(AccessorDeclSyntax)`, marked as code the analysis does not know.
        return owner.spec(.setter, accessor: specifier == "init" ? "init" : "set", at: here)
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
            let computed = Self.readers.union(Self.writers)
            if initializer, !list.contains(where: { computed.contains($0.accessorSpecifier.text) }) {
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
