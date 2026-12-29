/// `sanctuary why`: where each inferred effect of a function comes from. The solver already keeps, for every
/// (function, effect), the first witness it found; rounds are Jacobi rounds, so that witness is on a shortest path.
/// This file only reads those predecessors back out; it changes nothing about the solve.
public struct WhyHop: Sendable, Equatable {
    /// The call site (or, for the last hop, the declaration) the line is about.
    public var loc: SourceLoc
    public var text: String

    public var rendered: String { "  \(loc.file):\(loc.line): \(text)" }
}

/// One effect of one function and the chain that gives it.
public struct WhyEffect: Sendable, Equatable {
    public var effect: String
    public var has: Bool
    /// The shortest call chain, one hop per entry; the last entry names the origin.
    public var hops: [WhyHop]
    /// What the origin is: `catalog`, `assume`, `annotation`, `unknown`, `callback`, `access` or `other`.
    public var originKind: String
    /// A short key for counting origins: the catalog symbol, the `assume:` key, the annotated function.
    public var originKey: String
}

/// `unsafe` that a dependency performs behind its API: the edge into the caller, and the chain below it.
public struct WhyContained: Sendable, Equatable {
    public var hop: WhyHop
    public var hops: [WhyHop]
}

public struct WhyFunction: Sendable, Equatable {
    public var name: String
    public var loc: SourceLoc
    public var effects: [WhyEffect]
    public var contained: [WhyContained]

    /// The report as text. `effect` is the one asked for, when `--effect` limited the output.
    public func lines(effect asked: String?, showContained: Bool) -> [String] {
        var out: [String] = []
        let shown = effects.filter { $0.has }
        if let asked {
            guard let e = effects.first(where: { $0.effect == asked }), e.has else {
                out.append("\(name) (\(loc.file):\(loc.line)) does not have .\(asked)")
                out += containedLines(asked: asked, showContained: showContained)
                return out
            }
            out += describe(e)
            out += containedLines(asked: asked, showContained: showContained)
            return out
        }
        if shown.isEmpty { out.append("\(name) (\(loc.file):\(loc.line)) has no effects (pure)") }
        for e in shown { out += describe(e) }
        out += containedLines(asked: nil, showContained: showContained)
        return out
    }

    private func describe(_ e: WhyEffect) -> [String] {
        ["\(name) (\(loc.file):\(loc.line)) has .\(e.effect)"] + e.hops.map(\.rendered)
    }

    private func containedLines(asked: String?, showContained: Bool) -> [String] {
        guard asked == nil || asked == "unsafe", !contained.isEmpty else { return [] }
        var out = ["  contained .unsafe (hidden by contain_unsafe, not part of the inferred set):"]
        for c in contained {
            if showContained {
                out += c.hops.map { "  [contained] " + $0.rendered.dropFirst(2) }
            } else if let last = c.hops.last {
                out.append("  [contained] " + c.hop.rendered.dropFirst(2))
                if c.hops.count > 1 { out.append("  [contained] ... " + last.rendered.dropFirst(2)) }
                out.append("  (--show-contained prints every hop)")
            }
        }
        return out
    }
}

/// How many project functions have an effect for one origin.
public struct OriginCount: Sendable, Equatable {
    public var origin: String
    public var functions: Int
}

/// Read access to the solved graph, kept after `Analyzer` has run.
public final class Provenance {
    let solver: Solver

    init(_ solver: Solver) { self.solver = solver }

    /// The functions a name or `file:line` selects. The project's own functions are preferred; dependency
    /// functions are searched only when no project function matches.
    public func why(function spec: String) -> [WhyFunction] {
        var matched = solver.matching(spec)
        if matched.contains(where: { !$0.isDependency }) { matched.removeAll { $0.isDependency } }
        return matched.map { solver.inFile(solver.whyFunction($0)) }
    }

    /// For every project function that has `effect`, the origin of the chain, counted: by the symbol or entry
    /// that causes it, and by the function that contains that call.
    public func originSummary(effect: String) -> (bySymbol: [OriginCount], byFunction: [OriginCount]) {
        var symbols: [String: Int] = [:]
        var functions: [String: Int] = [:]
        for f in solver.facts.funcs where !f.isDependency && f.hasBody {
            guard let key = solver.effectKey(f, effect) else { continue }
            let chain = solver.walk(f, key)
            symbols["\(chain.kind): \(chain.key)", default: 0] += 1
            functions["\(chain.kind): \(chain.key) in \(chain.last.qualifiedName)", default: 0] += 1
        }
        func sorted(_ d: [String: Int]) -> [OriginCount] {
            d.map { OriginCount(origin: $0.key, functions: $0.value) }
                .sorted { ($1.functions, $0.origin) < ($0.functions, $1.origin) }
        }
        return (sorted(symbols), sorted(functions))
    }
}

extension Solver {
    /// The key `eff` holds `effect` under: `unsafe` is held as `unsafe/contained` by dependency functions when
    /// containment is on. Nil when the function does not have the effect.
    func effectKey(_ f: FuncInfo, _ effect: String) -> String? {
        let have = eff[f.id] ?? []
        if have.contains(effect) { return effect }
        if effect == "unsafe", have.contains(Solver.containedUnsafe) { return Solver.containedUnsafe }
        return nil
    }

    /// Functions named `spec`: a qualified name, a name without labels, a property name, or `file:line`.
    func matching(_ spec: String) -> [FuncInfo] {
        let candidates = facts.funcs.filter(\.hasBody)
        if let colon = spec.lastIndex(of: ":"), let line = Int(spec[spec.index(after: colon)...]) {
            let file = String(spec[..<colon])
            if !file.isEmpty {
                return candidates.filter { f in
                    let lines = [f.loc, f.ownerLoc, f.defLoc].map { $0.map { inFile($0).line } }
                    return (f.loc.file == file || f.loc.file.hasSuffix("/" + file)) && lines.contains(line)
                }
            }
        }
        return candidates.filter { f in
            let property = f.kind.isAccessor ? f.typeName.map { "\($0).\(f.name)" } ?? f.name : nil
            return f.qualifiedName == spec || f.qualifiedName.hasPrefix(spec + "(") || property == spec
        }
    }

    /// One chain, from `f` to the origin of `key`.
    struct Chain {
        var hops: [WhyHop]
        var kind: String
        var key: String
        /// The function that holds the origin: the last one on the chain.
        var last: FuncInfo
    }

    /// The key under which `g` holds the effect a caller holds as `key`: contained `unsafe` turns hidden at the
    /// package boundary, so the key changes along the chain.
    private func nextKey(_ g: FuncInfo, after key: String) -> String {
        if wit[g.id]?[key] != nil || key == "unsafe" { return key }
        return [Solver.containedUnsafe, Solver.hiddenUnsafe].first { wit[g.id]?[$0] != nil } ?? key
    }

    /// `@Pure` or `@Effects(...)`, with the `unchecked:` reason when there is one.
    private func annotationText(_ g: FuncInfo, _ d: Set<EffectName>) -> String {
        let set =
            d.isEmpty ? "@Pure" : "@Effects(" + d.sorted().map { "." + $0 }.joined(separator: ", ") + ")"
        return set + (g.unchecked.map { " (unchecked: \($0))" } ?? "")
    }

    func walk(_ f: FuncInfo, _ start: String) -> Chain {
        var key = start
        var hops: [WhyHop] = []
        var cur = f
        var seen: Set<Int> = [f.id]
        while let w = wit[cur.id]?[key] {
            guard let g = w.via else {
                let (kind, name, text) = originText(w, effect: key.hasPrefix("unsafe/") ? "unsafe" : key)
                hops.append(WhyHop(loc: w.site.loc, text: "\(cur.qualifiedName) -> \(text)"))
                return Chain(hops: hops, kind: kind, key: name, last: cur)
            }
            let boundary = key == Solver.hiddenUnsafe && nextKey(g, after: key) == Solver.containedUnsafe
            let calls =
                "\(cur.qualifiedName) calls \(g.qualifiedName)"
                + (boundary ? " (.unsafe is contained here)" : "")
            let via = callbackPairs.contains(cur.id << 32 | g.id) ? " (framework callback)" : ""
            hops.append(WhyHop(loc: w.site.loc, text: calls + via))
            if let d = g.declared {
                // Callers see the declaration. When the body also infers the effect, the chain goes on into it: the
                // declaration may itself have been written from an inference (`sanctuary annotate`).
                let body = g.unchecked == nil && wit[g.id]?[key] != nil
                let tail = body ? "its body infers it as follows" : "origin is the annotation"
                hops.append(
                    WhyHop(
                        loc: g.loc, text: "\(g.qualifiedName) is annotated \(annotationText(g, d)): \(tail)"))
                if body, seen.insert(g.id).inserted {
                    cur = g
                    key = nextKey(g, after: key)
                    continue
                }
                return Chain(hops: hops, kind: "annotation", key: g.qualifiedName, last: g)
            }
            if !seen.insert(g.id).inserted {
                hops.append(
                    WhyHop(loc: g.loc, text: "\(g.qualifiedName) is already on this chain (recursion)"))
                return Chain(hops: hops, kind: "other", key: "recursion", last: g)
            }
            cur = g
            key = nextKey(g, after: key)
        }
        return Chain(hops: hops, kind: "other", key: "unmodelled", last: cur)
    }

    private func originText(_ w: Witness, effect: String) -> (kind: String, key: String, text: String) {
        if let a = w.assumed {
            let reason = config.assume.first { $0.symbol == a }?.reason
            let why = reason.map { " (reason: \($0))" } ?? ""
            return ("assume", a, "assume: '\(a)'\(why) gives .\(effect)")
        }
        if w.unknown {
            return (
                "unknown", w.leaf, "unknown callee '\(w.leaf)': no catalog entry, no source, assumed .unknown"
            )
        }
        if let o = w.origin {
            return ("unknown", o, "'\(w.leaf)': .\(effect) from \(o)")
        }
        if w.access { return ("access", w.leaf, "\(w.leaf): an access, not a call, gives .\(effect)") }
        if effect == "unknown" {
            return ("unknown", w.leaf, "'\(w.leaf)': .unknown from an unmodelled construct")
        }
        return ("catalog", w.leaf, "catalog entry '\(w.leaf)' gives .\(effect)")
    }

    func whyFunction(_ f: FuncInfo) -> WhyFunction {
        var effects: [WhyEffect] = []
        let names = visible(f)
        for name in names.sorted() {
            guard let key = effectKey(f, name) else { continue }
            let c = walk(f, key)
            effects.append(
                WhyEffect(effect: name, has: true, hops: c.hops, originKind: c.kind, originKey: c.key))
        }
        if !names.contains("unsafe") {
            effects.append(WhyEffect(effect: "unsafe", has: false, hops: [], originKind: "", originKey: ""))
        }
        var contained: [WhyContained] = []
        if (eff[f.id] ?? []).contains(Solver.hiddenUnsafe) {
            let c = walk(f, Solver.hiddenUnsafe)
            if let first = c.hops.first { contained.append(WhyContained(hop: first, hops: c.hops)) }
        }
        return WhyFunction(name: f.qualifiedName, loc: f.loc, effects: effects, contained: contained)
    }
}

extension Provenance {
    /// Project functions annotated with `effect` whose body does not infer it: declarations that were written
    /// before the cause went away (for instance before `contain_unsafe` was switched on).
    public func staleDeclarations(effect: String) -> Int {
        solver.facts.funcs.filter { f in
            !f.isDependency && f.hasBody && f.declared?.contains(effect) == true
                && solver.effectKey(f, effect) == nil
        }.count
    }
}

extension Solver {
    /// Whether `unsafe` performed in `f` is the package's own business: `f` is in a dependency and the config
    /// contains dependency `unsafe`.
    func containsUnsafe(of f: FuncInfo) -> Bool {
        config.containUnsafe == .dependencies && f.isDependency
    }

    /// The inferred effects of `f` as reported: `unsafe` held inside its own package counts, `unsafe` hidden by
    /// containment does not.
    func visible(_ f: FuncInfo) -> Set<EffectName> {
        Set(
            (eff[f.id] ?? []).compactMap {
                switch $0 {
                case Solver.hiddenUnsafe: return nil
                case Solver.containedUnsafe: return "unsafe"
                case Solver.ownState: return Solver.sharedState
                default: return $0
                }
            })
    }
}
