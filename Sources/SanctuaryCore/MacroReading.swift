import IndexStoreDB
import SwiftSyntax

/// What the analysis has read of the code that macros wrote, and the index in terms of the expanded text.
///
/// The index records every symbol that an expansion uses or declares at one place: the `#` or `@` of the use in the
/// file. Here each one goes to the names in the expanded text that spell it. A macro counts as read when its code is
/// in place, for every role that runs code, and nothing the index saw at that place is missing from it. Anything else
/// stays `.unknown`, as if there were no expansion.
struct MacroReading {
    /// The places, in the expanded text, of the attributes whose macros have been read.
    private(set) var read: Set<LocKey> = []
    /// `#name(...)` whose code is in place but is not all of what the compiler saw.
    private(set) var partly: [(name: String, at: SourceLoc)] = []
    private(set) var index: IndexData?

    init(_ sources: [ExpandedSource], roles: [String: Set<String>], index: IndexData?) {
        self.index = index
        guard !sources.isEmpty else { return }
        if let index { self.index = IndexData(copying: index) }
        for s in sources { add(s, roles: roles) }
    }

    private mutating func add(_ s: ExpandedSource, roles: [String: Set<String>]) {
        var claims = SymbolClaims(s)
        let occurrences = index.map { ix in ix.occurrences.filter { $0.key.file == s.path } } ?? [:]
        for u in s.uses {
            let pieces = s.pieces.filter { $0.uses.contains(u) }
            let implicit = (occurrences[u.at] ?? []).filter {
                $0.roles.contains(.implicit) && $0.kind != .parameter
            }
            let missing = claims.claim(implicit, pieces)
            let read =
                isRead(u, pieces, missing: missing, implicit, roles: roles[u.name])
                || pieces.isEmpty && s.hasSavedExpansions && Self.isConstant(u, implicit)
            guard read else {
                if let p = pieces.first, !u.isAttribute {
                    partly.append((u.name, s.place(ofExpanded: p.range.lowerBound)))
                }
                continue
            }
            if let at = s.expanded(u.nameAt) { self.read.insert(at) }
            for p in pieces { self.read.formUnion(claims.attributes(in: p)) }
        }
        if let index { claims.move(occurrences, in: index) }
    }

    private func isRead(
        _ u: MacroUse, _ pieces: [ExpandedSource.Piece], missing: [IndexOcc], _ implicit: [IndexOcc],
        roles: Set<String>?
    ) -> Bool {
        let kinds = Set(pieces.map(\.kind.role))
        // Roles whose code the compiler saves whenever there is any that can run.
        let running: Set<String> = ["body", "accessor", "preamble", "freestanding"]
        if let roles {
            let needed = index == nil ? roles : roles.intersection(running)
            guard needed.isSubset(of: kinds) else { return false }
        } else if pieces.isEmpty || index == nil && u.isAttribute {
            return false
        }
        let inside = Set(pieces.compactMap(\.name)).union(pieces.flatMap(\.inner))
        for o in implicit where o.kind == .macro {
            guard inside.contains(QualifiedNames.baseName(of: o.name)) else { return false }
        }
        return !missing.contains(where: Self.speaks)
    }

    /// `#stringify(1 + 2)`: the compiler has worked out the value, so there is no code to save. What the index has is
    /// arithmetic of the standard library.
    private static func isConstant(_ u: MacroUse, _ implicit: [IndexOcc]) -> Bool {
        !u.isAttribute && !implicit.isEmpty
            && implicit.allSatisfy { o in
                o.usr.hasPrefix("s:S")
                    && (o.isTypeLike || Syntactic.isOperatorName(QualifiedNames.baseName(of: o.name)))
            }
    }

    /// Whether a symbol is one that the code names. The others stand for syntax: a literal, a loop, an accessor.
    private static func speaks(_ o: IndexOcc) -> Bool {
        if o.isTypeLike || o.isAccessor || o.kind == .constructor || o.kind == .extension { return false }
        let base = QualifiedNames.baseName(of: o.name)
        let bySyntax: Set<String> = [
            "makeIterator", "next", "makeAsyncIterator", "~=", "wrappedValue", "projectedValue",
            "callAsFunction",
        ]
        return !bySyntax.contains(base) && !base.hasPrefix("append") && !base.hasPrefix("build")
            && !base.hasPrefix("_")
    }
}

/// Gives the symbols that the index has at the place of a macro's use to the names in the macro's code.
private struct SymbolClaims {
    private let source: ExpandedSource
    private var given: [LocKey: [IndexOcc]] = [:]
    private var definitions: [String: [LocKey]] = [:]

    init(_ s: ExpandedSource) { source = s }

    mutating func claim(_ symbols: [IndexOcc], _ pieces: [ExpandedSource.Piece]) -> [IndexOcc] {
        var taken: Set<Int> = []
        for p in pieces {
            for t in source.tokens(in: p.range) {
                for (i, o) in symbols.enumerated() where Self.spells(t.text, o) {
                    taken.insert(i)
                    given[t.at, default: []].append(o)
                    if o.isDefinition { definitions[o.usr, default: []].append(t.at) }
                }
            }
        }
        for (i, o) in symbols.enumerated()
        where !taken.contains(i) && o.kind == .constructor && o.isDefinition {
            // The initialiser that the compiler adds to a type that the macro wrote is at the type's name.
            guard let type = definitions.keys.filter(o.usr.hasPrefix).max(by: { $0.count < $1.count }) else {
                continue
            }
            taken.insert(i)
            for at in definitions[type] ?? [] { given[at, default: []].append(o) }
            definitions[o.usr] = definitions[type]
        }
        return symbols.enumerated().filter { !taken.contains($0.offset) }.map(\.element)
    }

    /// The attributes in a piece whose macros' code is in place as well.
    func attributes(in p: ExpandedSource.Piece) -> [LocKey] {
        source.attributes(in: p.range).filter { p.inner.contains($0.name) }.map(\.at)
    }

    /// Writes the symbols of the file into `index` at their places in the expanded text.
    func move(_ occurrences: [LocKey: [IndexOcc]], in index: IndexData) {
        let anchors = Dictionary(grouping: source.uses, by: \.at)
        for key in occurrences.keys { index.occurrences[key] = nil }
        var moved: [LocKey: [IndexOcc]] = given
        var unplaced: Set<String> = []
        for (key, occs) in occurrences {
            var rest = occs
            var place = source.expanded(key)
            if let uses = anchors[key] {
                rest = occs.filter { !($0.roles.contains(.implicit) && isGiven($0)) }
                for o in rest where o.isDefinition && o.roles.contains(.implicit) {
                    // A property of the file whose accessor a macro wrote; one it wrote has its code in place.
                    let property = o.isAccessor ? index.parentOf[o.usr] : nil
                    if let property, definitions[property] != nil { continue }
                    unplaced.insert(property ?? o.usr)
                }
                if place == nil {
                    place = source.pieces.first { $0.uses.contains(where: uses.contains) }
                        .map { LocKey(source.place(ofExpanded: $0.range.lowerBound)) }
                    // What the file wrote there is the use itself, which the code replaces.
                    rest = rest.filter { $0.roles.contains(.implicit) }
                }
            }
            if let place, !rest.isEmpty { moved[place, default: []] += rest }
        }
        index.occurrences.merge(moved) { $0 + $1 }
        for (usr, keys) in index.definitions where keys.contains(where: { $0.file == source.path }) {
            index.definitions[usr] =
                definitions[usr]
                ?? keys.map { $0.file == source.path ? source.expanded($0) ?? $0 : $0 }
        }
        index.unreadMacroSymbols.formUnion(unplaced)
    }

    private func isGiven(_ o: IndexOcc) -> Bool {
        given.values.contains { $0.contains { $0.usr == o.usr && $0.roles == o.roles } }
    }

    /// Whether `text`, a token, is how `o` is written.
    private static func spells(_ text: String, _ o: IndexOcc) -> Bool {
        if o.isAccessor {
            guard o.isDefinition else { return o.name.hasSuffix(":" + text) }
            switch o.subKind {
            case .accessorGetter: return ["get", "_read", "read", "borrow", "{"].contains(text)
            case .accessorSetter: return ["set", "_modify", "modify", "mutate"].contains(text)
            case .swiftAccessorWillSet: return text == "willSet"
            case .swiftAccessorDidSet: return text == "didSet"
            default: return false
            }
        }
        let base = QualifiedNames.baseName(of: o.name)
        if o.kind == .destructor { return text == "deinit" }
        if o.kind == .constructor {
            if text == "init" { return true }
            guard !o.isDefinition else { return false }
            return o.usr.contains("\(text.utf8.count)\(text)") || standard[text].map(o.usr.contains) ?? false
        }
        return base == text || base == "callAsFunction" && text == "(" || base == "subscript" && text == "["
    }

    /// The short codes that a mangled name has for types of the standard library.
    private static let standard = [
        "Int": "Si", "String": "SS", "Bool": "Sb", "Double": "Sd", "Float": "Sf", "Array": "Sa", "Set": "Sh",
        "Dictionary": "SD", "Optional": "Sq", "UInt": "Su", "Character": "SJ", "Range": "Sn",
        "Substring": "Ss",
    ]
}

extension ExpandedSource {
    struct Name {
        var text: String
        var at: LocKey
    }

    /// The tokens a macro wrote in `range`.
    func tokens(in range: Range<Int>) -> [Name] {
        tree.tokens(viewMode: .sourceAccurate).compactMap { t in
            let at = t.positionAfterSkippingLeadingTrivia.utf8Offset
            guard range.contains(at) else { return nil }
            let text = t.text.hasPrefix("`") ? String(t.text.dropFirst().dropLast()) : t.text
            return Name(text: text, at: LocKey(place(ofExpanded: at)))
        }
    }

    func attributes(in range: Range<Int>) -> [(name: String, at: LocKey)] {
        final class Finder: SyntaxVisitor {
            var found: [(String, Int)] = []
            override func visit(_ n: AttributeSyntax) -> SyntaxVisitorContinueKind {
                let at = n.attributeName.positionAfterSkippingLeadingTrivia.utf8Offset
                found.append((Syntactic.simpleName(n.attributeName), at))
                return .visitChildren
            }
        }
        let f = Finder(viewMode: .sourceAccurate)
        f.walk(tree)
        return f.found.filter { range.contains($0.1) }.map { ($0.0, LocKey(place(ofExpanded: $0.1))) }
    }
}

extension ProgramFacts {
    /// Drops the doubts about macros that have been read.
    mutating func apply(_ reading: MacroReading) {
        readMacros = reading.read
        for (type, places) in typeMacros where places.allSatisfy(reading.read.contains) {
            macroTypes.remove(type)
            stateVars.removeAll { $0.owner == type && $0.effect == "unknown" }
        }
        for (name, at) in reading.partly {
            let around = funcs.filter { $0.hasBody && ($0.region?.contains(at) ?? false) }
            let owner = around.max { ($0.loc.line, $0.loc.column) < ($1.loc.line, $1.loc.column) }
            owner?.unmodelled.append(("#\(name)", at))
        }
    }
}
