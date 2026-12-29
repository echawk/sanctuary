/// Positions as the user sees them: in the file, not in the text with the macros' code in place.
extension Solver {
    func inFile(_ l: SourceLoc) -> SourceLoc { sources[l.file]?.written(l) ?? l }

    /// Whether a macro wrote the declaration of `f`.
    func isWrittenByMacro(_ f: FuncInfo) -> Bool {
        sources[f.loc.file]?.isWrittenByMacro(f.ownerLoc ?? f.loc) ?? false
    }

    func inFile(_ r: Report) -> Report {
        guard !sources.isEmpty else { return r }
        var out = r
        for i in out.functions.indices {
            out.functions[i].loc = inFile(out.functions[i].loc)
            for j in out.functions[i].violations.indices {
                out.functions[i].violations[j].loc = inFile(out.functions[i].violations[j].loc)
            }
        }
        for i in out.diagnostics.indices {
            out.diagnostics[i].loc = inFile(out.diagnostics[i].loc)
            for j in out.diagnostics[i].notes.indices {
                out.diagnostics[i].notes[j].loc = inFile(out.diagnostics[i].notes[j].loc)
            }
        }
        return out
    }

    func inFile(_ w: WhyFunction) -> WhyFunction {
        guard !sources.isEmpty else { return w }
        func hop(_ h: WhyHop) -> WhyHop { WhyHop(loc: inFile(h.loc), text: h.text) }
        var out = w
        out.loc = inFile(w.loc)
        for i in out.effects.indices { out.effects[i].hops = out.effects[i].hops.map(hop) }
        out.contained = w.contained.map { WhyContained(hop: hop($0.hop), hops: $0.hops.map(hop)) }
        return out
    }

    func inFile(_ s: AnnotationSite) -> AnnotationSite? {
        var out = s
        out.key = inFile(s.key)
        return out
    }
}
