/// Property wrappers and result builders: the compiler wires them in, so the syntax shows no call.
extension Solver {
    /// A read or write of a wrapped property runs the wrapper's `wrappedValue` accessors; `$name` reads
    /// its `projectedValue`.
    func wrapperAccessors(for ref: PropRef, in f: FuncInfo) -> [FuncInfo] {
        let projected = ref.name.hasPrefix("$")
        let base = projected ? String(ref.name.dropFirst()) : ref.name
        if ref.bare, f.locals.contains(ref.name) { return [] }
        let named = facts.wrappedProps.filter { $0.name == base && wrapperOwnerMatches($0, ref, in: f) }
        return wrapperAccessors(of: named, projected: projected, access: ref.access)
    }

    /// The `wrappedValue` (or `projectedValue`) accessors of the wrappers on `wrapped` that `access` runs.
    func wrapperAccessors(of wrapped: [WrappedProp], projected: Bool, access: Access) -> [FuncInfo] {
        let accessors = props[projected ? "projectedValue" : "wrappedValue"] ?? []
        var out: [FuncInfo] = []
        for w in wrapped {
            for attr in w.attributes where facts.wrapperTypes.contains(attr) {
                out += accessors.filter { $0.typeName == attr && runs($0, for: access) }
            }
        }
        return out
    }

    func wrapperOwnerMatches(_ w: WrappedProp, _ ref: PropRef, in f: FuncInfo) -> Bool {
        if ref.bare { return w.owner == nil || w.owner == f.typeName }
        guard let q = ref.qualifier else { return true }
        if q == "self" || q == "Self" { return f.typeName == nil || w.owner == f.typeName }
        if facts.typeNames.contains(q) { return w.owner == q }
        return true
    }

    /// A wrapped stored property is initialised by the wrapper's initialiser when its type is constructed.
    func addWrapperInitialisers() {
        for w in facts.wrappedProps {
            guard let owner = w.owner else { continue }
            for attr in w.attributes where facts.wrapperTypes.contains(attr) {
                implicit[owner, default: []] += (byName["init"] ?? []).filter { $0.typeName == attr }
            }
        }
    }

    /// A wrapped local or parameter makes the wrapper and runs its accessors in this body. The index records none of
    /// it, so every accessor counts where the variable is declared.
    func addLocalWrappers(_ f: FuncInfo) {
        for w in f.localWrappers {
            addUnknownWrapper(unknownWrapperAttributes([w]), name: w.name, at: w.loc, in: f)
            let own = w.attributes.filter { facts.wrapperTypes.contains($0) }
            let inits = (byName["init"] ?? []).filter { own.contains($0.typeName ?? "") }
            let accessors = ((props["wrappedValue"] ?? []) + (props["projectedValue"] ?? [])).filter {
                own.contains($0.typeName ?? "") && $0.hasBody
            }
            let site = CallSite(
                loc: w.loc, kind: .bare, qualifier: nil, name: w.name, labels: nil,
                display: "property wrapper of '\(w.name)'")
            addEdge(f, site, inits + accessors + own.flatMap { implicit[$0] ?? [] })
        }
    }

    private static let builderMethodNames = [
        "buildBlock", "buildExpression", "buildOptional", "buildEither", "buildArray",
        "buildLimitedAvailability", "buildFinalResult", "buildPartialBlock",
    ]

    func builderMethods(of type: String) -> [FuncInfo] {
        Self.builderMethodNames.flatMap { (byName[$0] ?? []).filter { $0.typeName == type && $0.hasBody } }
    }

    /// A declaration marked with a result builder runs the builder's `build*` methods when its body runs.
    func addBuilderEdges() {
        for f in facts.funcs where f.hasBody {
            enter(f)
            for b in f.builders.sorted() where facts.builderTypes.contains(b) {
                let site = CallSite(
                    loc: f.loc, kind: .bare, qualifier: nil, name: b, labels: nil,
                    display: "result builder \(b)")
                addEdge(f, site, builderMethods(of: b))
            }
        }
    }

    /// Builder methods a call to `target` runs for closures passed to its `@Builder` parameters.
    func builderMethods(forCallTo target: FuncInfo) -> [FuncInfo] {
        target.paramBuilders.filter { facts.builderTypes.contains($0) }.sorted().flatMap(builderMethods(of:))
    }
}

/// Attributes on a stored property that are not property wrappers, and framework wrappers that only
/// store a value. Any other attribute may be a wrapper whose accessor code the sources do not show
/// (`@AppStorage` reads `UserDefaults`), so reading the property is an unknown callee.
enum WrapperCatalog {
    static let pureWrappers: Set<String> = [
        "State", "Binding", "Bindable", "Environment", "EnvironmentObject", "StateObject",
        "ObservedObject", "Published", "FocusState", "FocusedValue", "FocusedBinding", "GestureState",
        "Namespace", "ScaledMetric", "Option", "Argument", "Flag", "OptionGroup", "TaskLocal",
        "ObservationIgnored", "ObservationTracked", "UIApplicationDelegateAdaptor", "Entry",
    ]

    static let notWrappers: Set<String> = [
        "Pure", "Effects", "MainActor", "Sendable", "available", "discardableResult", "objc", "nonobjc",
        "IBOutlet", "IBInspectable", "IBAction", "NSManaged", "inlinable", "usableFromInline",
        "preconcurrency", "unchecked", "_spi", "_transparent", "inline", "frozen", "exclusivity",
        "_alwaysEmitIntoClient", "_disfavoredOverload", "_semantics", "_optimize", "_effects", "backDeployed",
        "retroactive", "implementationOnly", "nonisolated", "isolated", "globalActor", "unsafe", "safe",
    ]
}

extension Solver {
    /// Wrapper attributes in `wrapped` that the analysis cannot see into.
    func unknownWrapperAttributes(_ wrapped: [WrappedProp]) -> [String] {
        var out: [String] = []
        for w in wrapped {
            for (i, a) in w.attributes.enumerated()
            where !(i < w.attributeLocs.count && facts.readMacros.contains(LocKey(w.attributeLocs[i])))
                && !facts.wrapperTypes.contains(a) && !WrapperCatalog.pureWrappers.contains(a)
                && !WrapperCatalog.notWrappers.contains(a) && !facts.globalActors.contains(a)
                && !out.contains(a)
            {
                out.append(a)
            }
        }
        return out
    }

    /// The read or write of a property with an unknown wrapper runs code the sources do not show: `.unknown`.
    func addUnknownWrapper(_ attrs: [String], name: String, at loc: SourceLoc, in f: FuncInfo) {
        for a in attrs {
            let display = "@\(a) property '\(name)'"
            let site = CallSite(
                loc: loc, kind: .member, qualifier: nil, name: name, labels: nil, display: display)
            countUnknown(display, in: f)
            addIntrinsic(f, "unknown", Witness(site: site, via: nil, leaf: display, unknown: true))
        }
    }
}
