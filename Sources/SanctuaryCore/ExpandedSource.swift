import SwiftSyntax

/// A source file with the code its macros wrote put in place (design decision 29).
///
/// The text of an expansion goes where the compiler puts it: over `#name(...)`, before the closing brace of a type,
/// after a declaration. The result is one Swift file, so everything that reads syntax works on it as it is. Positions
/// in it are positions in the expanded text; `written(_:)` leads back to the file, and `expanded(_:)` from it.
final class ExpandedSource {
    /// A stretch of the expanded text: `count` bytes of the file from `source` on, or a macro's code that stands
    /// where `source` is.
    private struct Stretch {
        var out: Int
        var count: Int
        var source: Int
        var isMacro: Bool
    }
    /// The code written for one use of a macro, or for a macro that such code uses.
    struct Piece {
        var name: String?
        var kind: MacroExpansion.Kind
        var range: Range<Int>
        /// The uses in the file that this may belong to: the index records its symbols at their positions.
        var uses: [MacroUse]
        /// The macros that this code uses itself and whose code is in place too.
        var inner: Set<String>
    }

    let path: String
    let tree: SourceFileSyntax
    /// The uses of macros that the analysis has no other knowledge of, in the file as written.
    let uses: [MacroUse]
    private(set) var pieces: [Piece] = []
    /// The build that wrote the index saved expansions of this file: one that is missing holds no code that runs.
    let hasSavedExpansions: Bool
    private var stretches: [Stretch] = []
    private let source: SourceLocationConverter
    private let target: SourceLocationConverter

    /// Nil when the file uses no macro that the analysis does not know.
    init?(path: String, text: String, tree original: SourceFileSyntax, expansions: MacroExpansions) {
        let uses = MacroUses.find(in: original, path: path)
        guard !uses.all.isEmpty else { return nil }
        self.path = path
        self.uses = uses.all
        hasSavedExpansions = !expansions.used(in: path).isEmpty
        source = SourceLocationConverter(fileName: path, tree: original)
        let writer = ExpansionWriter(
            bytes: Array(text.utf8), tree: original, uses: uses, expansions: expansions)
        writer.write(expansions.used(in: path))
        var tree = SourceParser.parse(writer.text)
        if tree.hasError, !original.hasError {
            // Code that does not read as Swift where it was put: the macros stay unread.
            tree = original
            stretches = [Stretch(out: 0, count: text.utf8.count, source: 0, isMacro: false)]
        } else {
            pieces = writer.pieces
            stretches = writer.stretches.map {
                Stretch(out: $0.out, count: $0.count, source: $0.source, isMacro: $0.isMacro)
            }
        }
        self.tree = tree
        target = SourceLocationConverter(fileName: path, tree: tree)
    }

    // MARK: positions

    /// The place in the file that a place in the expanded text comes from; for a macro's code, where it was put.
    func written(_ l: SourceLoc) -> SourceLoc {
        guard let s = stretch(at: offset(l, target)) else { return l }
        let at = s.isMacro ? s.source : s.source + offset(l, target) - s.out
        return place(at, source)
    }

    /// Whether a macro wrote the code at `l`, a place in the expanded text.
    func isWrittenByMacro(_ l: SourceLoc) -> Bool { stretch(at: offset(l, target))?.isMacro ?? false }

    /// Where the text at `key`, a place in the file, is in the expanded text; nil for text that a macro replaced.
    func expanded(_ key: LocKey) -> LocKey? {
        let at = offset(SourceLoc(file: key.file, line: key.line, column: key.column), source)
        guard let s = stretches.first(where: { !$0.isMacro && $0.source <= at && at < $0.source + $0.count })
        else {
            return nil
        }
        return LocKey(place(s.out + at - s.source, target))
    }

    func place(ofExpanded offset: Int) -> SourceLoc { place(offset, target) }

    private func stretch(at out: Int) -> Stretch? { stretches.last { $0.out <= out } }

    private func offset(_ l: SourceLoc, _ c: SourceLocationConverter) -> Int {
        c.position(ofLine: l.line, column: l.column).utf8Offset
    }

    private func place(_ offset: Int, _ c: SourceLocationConverter) -> SourceLoc {
        let l = c.location(for: AbsolutePosition(utf8Offset: offset))
        return SourceLoc(file: path, line: l.line, column: l.column)
    }
}

/// `#name(...)` or `@Name` in a file, when the analysis has no knowledge of the macro.
struct MacroUse: Hashable {
    var name: String
    /// Where the index records what the expansion uses: the `#` or the `@`.
    var at: LocKey
    /// Where the name is.
    var nameAt: LocKey
    var isAttribute: Bool
}

/// Puts expansions into the text they belong to, those of the code that macros wrote included.
private final class ExpansionWriter {
    private var out: [UInt8] = []
    private(set) var stretches: [(out: Int, count: Int, source: Int, isMacro: Bool)] = []
    private(set) var pieces: [ExpandedSource.Piece] = []
    private var inner: Set<String> = []
    private let bytes: [UInt8]
    private let tree: SourceFileSyntax
    private let uses: MacroUses
    private let expansions: MacroExpansions

    var text: String { String(decoding: out, as: UTF8.self) }

    init(bytes: [UInt8], tree: SourceFileSyntax, uses: MacroUses, expansions: MacroExpansions) {
        self.bytes = bytes
        self.tree = tree
        self.uses = uses
        self.expansions = expansions
    }

    /// An expansion and the bytes of its parent that it stands for.
    private struct Edit {
        var from: Int
        var to: Int
        var expansion: MacroExpansion
    }

    func write(_ list: [MacroExpansion]) {
        var at = 0
        for e in edits(list, in: tree) {
            guard e.from >= at else { continue }
            copy(at..<e.from)
            let start = out.count
            inner = []
            insert(e.expansion, wrapped: isExpression(e), depth: 0)
            stretches.append((start, out.count - start, e.from, true))
            pieces.append(
                ExpandedSource.Piece(
                    name: e.expansion.name, kind: e.expansion.kind, range: start..<out.count,
                    uses: uses.behind(e.expansion, at: e.to), inner: inner))
            at = e.to
        }
        copy(at..<bytes.count)
    }

    private func copy(_ range: Range<Int>) {
        guard !range.isEmpty else { return }
        stretches.append((out.count, range.count, range.lowerBound, false))
        out += bytes[range]
    }

    private func insert(_ e: MacroExpansion, wrapped: Bool, depth: Int) {
        let text = Array(e.text.utf8)
        let nested = depth < 16 ? expansions.used(in: e) : []
        // An expression stands alone (`#sum * 2`); a declaration or statement gets lines of its own.
        let bare = [.accessor, .body].contains(e.kind) && !e.text.hasPrefix("{")
        let inline = e.kind == .accessor || e.kind == .body
        out += Array((wrapped ? "(" : bare ? " { " : inline ? " " : "\n").utf8)
        if nested.isEmpty {
            out += text
        } else {
            let tree = SourceParser.parse(e.text)
            var at = 0
            for n in edits(nested, in: tree) where n.from >= at {
                out += text[at..<n.from]
                if let name = n.expansion.name { inner.insert(name) }
                insert(n.expansion, wrapped: isExpression(n), depth: depth + 1)
                at = n.to
            }
            out += text[at...]
        }
        out += Array((wrapped ? ")" : bare ? " }\n" : "\n").utf8)
    }

    /// The edits of one text, in order. The new body of a function takes the place of the old one.
    private func edits(_ list: [MacroExpansion], in tree: SourceFileSyntax) -> [Edit] {
        let c = SourceLocationConverter(fileName: "", tree: tree)
        let all = list.filter { !MacroUses.isKnown($0) }.map { e -> Edit in
            let from = c.position(ofLine: e.start.line, column: e.start.column).utf8Offset
            let to = c.position(ofLine: e.end.line, column: e.end.column).utf8Offset
            let body = e.kind == .body ? BodyFinder.start(of: from, in: tree) : nil
            return Edit(from: body ?? from, to: to, expansion: e)
        }
        return all.enumerated().sorted { ($0.element.from, $0.offset) < ($1.element.from, $1.offset) }
            .map(\.element)
    }

    private func isExpression(_ e: Edit) -> Bool {
        guard e.expansion.kind == .freestanding else { return false }
        let items = SourceParser.parse(e.expansion.text).statements
        guard items.count == 1, let item = items.first?.item else { return false }
        return item.is(ExprSyntax.self)
    }
}

/// Finds the body of the function that ends at an offset.
private final class BodyFinder: SyntaxVisitor {
    private let end: Int
    private var found: Int?

    private init(_ end: Int) {
        self.end = end
        super.init(viewMode: .sourceAccurate)
    }

    static func start(of end: Int, in tree: SourceFileSyntax) -> Int? {
        let f = BodyFinder(end)
        f.walk(tree)
        return f.found
    }

    private func note(_ body: CodeBlockSyntax?) -> SyntaxVisitorContinueKind {
        if let body, body.endPositionBeforeTrailingTrivia.utf8Offset == end {
            found = found ?? body.positionAfterSkippingLeadingTrivia.utf8Offset
        }
        return .visitChildren
    }
    override func visit(_ n: FunctionDeclSyntax) -> SyntaxVisitorContinueKind { note(n.body) }
    override func visit(_ n: InitializerDeclSyntax) -> SyntaxVisitorContinueKind { note(n.body) }
    override func visit(_ n: DeinitializerDeclSyntax) -> SyntaxVisitorContinueKind { note(n.body) }
    override func visit(_ n: AccessorDeclSyntax) -> SyntaxVisitorContinueKind { note(n.body) }
}
