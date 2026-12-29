/// Attributes on declarations. Most say something to the compiler and run nothing; a macro may write or replace code,
/// and a result builder from another module calls functions the sources do not show.
enum KnownAttributes {
    /// Attributes of the language and toolchain that add no code to a declaration.
    static let names: Set<String> = WrapperCatalog.notWrappers.union(Collector.plainAttributes).union([
        "Sanctuary", "main", "dynamicCallable", "dynamicMemberLookup", "propertyWrapper", "resultBuilder",
        "objcMembers", "convention", "escaping", "autoclosure", "concurrent", "execution", "c", "cdecl",
        "_cdecl",
        "warn_unqualified_access", "abi", "_silgen_name", "_implementationOnly", "_specialize", "_marker",
        "_unsafeInheritExecutor", "_nonSendable", "_fixed_layout", "_eagerMove", "_noEagerMove", "_lifetime",
        "lifetime", "specialized", "diagnose", "testable", "exclusivity", "section", "used", "freestanding",
        "attached", "Test", "storageRestrictions",
        "Suite", "GKInspectable", "LLDBDebuggerFunction", "requires_stored_property_inits",
        "NSApplicationMain",
        "UIApplicationMain", "rethrows", "reasync", "noDerivative", "differentiable", "derivative",
        "transpose",
    ])

    /// Result builders of the toolchain and SDK, which only assemble values.
    static let builders: Set<String> = [
        "ViewBuilder", "ToolbarContentBuilder", "SceneBuilder", "CommandsBuilder", "TableColumnBuilder",
        "TableRowBuilder", "RegexComponentBuilder", "AlternationBuilder", "WidgetBundleBuilder",
        "ChartContentBuilder",
        "AccessibilityRotorContentBuilder", "TabContentBuilder",
    ]

    /// Macros on a type whose generated members are known (`Observable` tracks access to stored properties).
    static let onTypes: Set<String> = ["Observable", "ObservationTracked"]
}

extension Solver {
    /// An attribute the analysis does not know may be a macro that replaces the body or a result builder without
    /// source: `.unknown`, unless the project vouches for it in its catalog (`symbol: "@Name"`).
    func collectUnknownAttributes(_ f: FuncInfo) {
        for (name, at) in f.attributes where !isKnownAttribute(name, at: at) {
            let what = "@\(name)"
            let site = CallSite(loc: at, kind: .bare, qualifier: nil, name: what, labels: nil, display: what)
            if let known = extra[what] {
                noteAssumption(what)
                for e in known { addIntrinsic(f, e, Witness(site: site, via: nil, leaf: what)) }
                continue
            }
            countUnknown(what, in: f)
            addIntrinsic(f, "unknown", Witness(site: site, via: nil, leaf: what, unknown: true))
        }
    }

    private func isKnownAttribute(_ name: String, at loc: SourceLoc) -> Bool {
        if KnownAttributes.names.contains(name) || KnownAttributes.builders.contains(name)
            || WrapperCatalog.pureWrappers.contains(name) || facts.builderTypes.contains(name)
            || facts.wrapperTypes.contains(name) || facts.globalActors.contains(name)
            || facts.readMacros.contains(LocKey(loc))
        {
            return true
        }
        // With an index the compiler says what the name is: a class or actor is a global actor of another module.
        let occurrences = indexData?.occurrences[LocKey(loc)] ?? []
        return occurrences.contains { $0.kind == .class }
    }
}
