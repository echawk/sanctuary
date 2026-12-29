import Foundation

/// The report of a run, and the check that declarations are annotated.
extension Solver {
    // MARK: require_annotations

    func needsAnnotation(_ f: FuncInfo) -> Bool {
        guard f.hasBody, !f.isDependency, !isWrittenByMacro(f),
            config.effectiveRequireAnnotations.contains(where: { globMatches($0, f.loc.file) })
        else {
            return false
        }
        switch f.kind {
        case .function: return f.parent == nil
        case .initializer, .deinitializer, .getter, .setter, .observer: return true
        case .requirement, .propertyRequirement, .propertyInit, .closureValue: return false
        }
    }

    /// The declarations `require_annotations` checks, one entry per declaration. The accessors of one
    /// property or subscript are one declaration.
    func declarationGroups() -> [[FuncInfo]] {
        guard !config.effectiveRequireAnnotations.isEmpty else { return [] }
        var declarations: [[FuncInfo]] = []
        var byOwner: [SourceLoc: Int] = [:]
        for f in facts.funcs where needsAnnotation(f) {
            guard let owner = f.ownerLoc else {
                declarations.append([f])
                continue
            }
            if let i = byOwner[owner] {
                declarations[i].append(f)
            } else {
                byOwner[owner] = declarations.count
                declarations.append([f])
            }
        }
        return declarations
    }

    /// One warning per declaration without an annotation of its own or an inherited one.
    func missingAnnotations() -> [Diagnostic] {
        declarationGroups().compactMap { missingAnnotation($0) }
    }

    func missingAnnotation(_ nodes: [FuncInfo]) -> Diagnostic? {
        let annotated = nodes.contains { $0.declared != nil || !requirements(for: $0).isEmpty }
        guard !annotated, let first = nodes.first else { return nil }
        let inferred = Set(nodes.flatMap { visible($0) })
        let loc = first.ownerLoc ?? first.loc
        let names = inferred.sorted().map { "." + $0 }.joined(separator: ", ")
        let fix = inferred.isEmpty ? "@Pure" : annotationText(inferred)
        return Diagnostic(
            loc: loc, severity: .warning, message: "'\(first.qualifiedName)' has no effect annotation",
            group: .missingEffectAnnotation,
            notes: [
                .init(loc: loc, message: "inferred effects: \(inferred.isEmpty ? "none" : names)"),
                .init(loc: loc, message: "insert '\(fix)'"),
            ],
            fixIt: fix)
    }

    func report() -> Report {
        var reports: [FunctionReport] = []
        for f in facts.funcs {
            // Inside its own package contained `unsafe` is still `unsafe`; the marker never leaves the solver.
            let inferred = visible(f).sorted()
            let found = f.hasBody ? violations(of: f, inferred: inferred) : []
            diagnostics += found.map { $0.1 }
            reports.append(
                FunctionReport(
                    name: f.qualifiedName, loc: f.loc, declared: f.declared.map { $0.sorted() },
                    declaredBy: f.declared == nil ? nil : (f.pureByConfig ? "config" : "annotation"),
                    inferred: inferred, violations: found.map { $0.0 }, package: f.package))
        }
        diagnostics += missingAnnotations()
        let dependencyFiles = Set(facts.funcs.filter(\.isDependency).map(\.loc.file))
        if !dependencyFiles.isEmpty { diagnostics.removeAll { dependencyFiles.contains($0.loc.file) } }
        diagnostics.sort {
            ($0.loc.file, $0.loc.line, $0.loc.column) < ($1.loc.file, $1.loc.line, $1.loc.column)
        }
        var trust = TrustReport(
            catalogEntries: config.catalog, userEffects: userEffects, unknownCallees: unknownCounts)
        trust.dependencyUnknownCallees = dependencyUnknownCounts
        trust.assumptions = assumptionList()
        trust.builtinEntryCount = Catalog.entries.count
        var r = Report(functions: reports, trust: trust, diagnostics: diagnostics, parseErrors: [])
        if indexData != nil {
            r.index = IndexSummary(
                functionsIndexed: indexState.functionsIndexed,
                functionsSyntactic: facts.funcs.filter { !$0.isDependency && $0.hasBody && !isIndexed($0) }
                    .count,
                occurrencesUnattributed: indexState.occurrencesUnattributed,
                dependencyFunctions: facts.funcs.filter { $0.isDependency && $0.hasBody }.count,
                dependencyFunctionsSyntactic: facts.funcs.filter {
                    $0.isDependency && $0.hasBody && !isIndexed($0)
                }.count,
                staleIndexUnits: indexData?.staleUnits ?? 0, staleIndexFiles: indexData?.staleFiles ?? [],
                functionsUnmatched: facts.funcs.filter {
                    !$0.isDependency && $0.hasBody && !isIndexed($0) && indexState.files.contains($0.loc.file)
                }.count)
        }
        return r
    }
}
