import SwiftSyntax

/// What one mention of a property does with the functions the property holds, alone or in an optional, a collection
/// or a lock (design decision 28).
struct StorageUse {
    /// A function is taken out: passed on, bound to a name, returned, copied.
    var takes = false
    /// The function is called where the property is named.
    var calls = false
    /// Functions put in.
    var adds: [ValueExpr] = []
    /// The mention may put in functions that the syntax does not show.
    var unclear = false
    /// The value goes straight into another property, whose own mentions count, or to the call at this position.
    var moves = false
    var movesTo: SourceLoc?

    static var taken: StorageUse { StorageUse(takes: true) }
    static var unseen: StorageUse { StorageUse(takes: true, unclear: true) }

    mutating func merge(_ o: StorageUse) {
        takes = takes || o.takes
        calls = calls || o.calls
        unclear = unclear || o.unclear
        adds += o.adds
    }
}

/// The members of the toolchain's collections, optionals and locks, by what they do with what is inside.
enum ContainerMembers {
    /// Say something about the container and take nothing out.
    static let inspecting: Set<String> = [
        "count", "isEmpty", "capacity", "reserveCapacity", "removeAll", "keys", "indices", "startIndex",
        "endIndex", "lock", "unlock",
    ]
    /// Take out what they remove.
    static let removing: Set<String> = [
        "removeValue", "removeFirst", "removeLast", "remove", "popLast", "popFirst",
    ]
    static let adding: Set<String> = ["append", "insert", "updateValue"]
    static let reading: Set<String> = [
        "first", "last", "values", "map", "compactMap", "flatMap", "forEach", "filter", "reduce", "sorted",
        "reversed", "enumerated", "dropFirst", "dropLast", "prefix", "suffix", "lazy", "contains",
        "allSatisfy", "randomElement", "min", "max", "makeIterator", "unsafelyUnwrapped",
    ]
    /// Members whose closure receives the elements one by one.
    static let elementwise: Set<String> = [
        "forEach", "map", "compactMap", "flatMap", "filter", "first", "contains", "allSatisfy",
    ]
    /// Members that lend the protected value to a closure and return what the closure returns.
    static let locking: Set<String> = [
        "withLock", "withLockUnchecked", "withLockIfAvailable", "withCriticalRegion", "withLockedValue",
    ]
    /// Types that hold one value, which their initialiser takes.
    static let holders: Set<String> = ["Mutex", "OSAllocatedUnfairLock", "Optional"]
}

/// Reads a mention of a property outwards, from its name to the expression or statement that uses it.
struct StorageReader {
    /// Turns an expression into the value it may be (`Collector.value`).
    var value: (ExprSyntax) -> ValueExpr
    var position: (Syntax) -> SourceLoc

    func use(of e: ExprSyntax) -> StorageUse {
        var node = e
        var isElement = false
        while let p = node.parent {
            if p.is(ForceUnwrapExprSyntax.self) || p.is(OptionalChainingExprSyntax.self),
                let x = p.as(ExprSyntax.self)
            {
                node = x
            } else if let t = p.parent?.parent?.as(TupleExprSyntax.self), t.elements.count == 1 {
                node = ExprSyntax(t)
            } else if let s = p.as(SubscriptCallExprSyntax.self), s.calledExpression.id == node.id {
                node = ExprSyntax(s)
                isElement = true
            } else {
                break
            }
        }
        guard let parent = node.parent else { return .taken }
        if parent.is(InOutExprSyntax.self) { return .unseen }
        if let m = parent.as(MemberAccessExprSyntax.self), m.base?.id == node.id { return use(of: m) }
        if let c = parent.as(FunctionCallExprSyntax.self), c.calledExpression.id == node.id {
            return isElement ? .taken : StorageUse(calls: true)
        }
        if let seq = Syntactic.enclosingSequence(node) { return use(of: node, in: Array(seq.elements)) }
        if let arg = parent.as(LabeledExprSyntax.self),
            let call = arg.parent?.parent?.as(FunctionCallExprSyntax.self)
        {
            return StorageUse(takes: true, moves: true, movesTo: calleePosition(call))
        }
        return .taken
    }

    private func calleePosition(_ call: FunctionCallExprSyntax) -> SourceLoc {
        let callee = Syntactic.unwrappedCallee(call)
        return position(callee.as(MemberAccessExprSyntax.self).map { Syntax($0.declName) } ?? Syntax(callee))
    }

    /// An operand: `p = value`, `p += [value]`, `p == nil`, `other.p = p`.
    private func use(of node: ExprSyntax, in items: [ExprSyntax]) -> StorageUse {
        guard let i = items.firstIndex(where: { $0.id == node.id }) else { return .unseen }
        let next = i + 1 < items.count ? items[i + 1] : nil
        let after = Array(items.dropFirst(i + 2))
        if next?.is(AssignmentExprSyntax.self) == true {
            return StorageUse(adds: [Syntactic.folded(after, value)])
        }
        let word = next?.as(BinaryOperatorExprSyntax.self)?.operator.text
        if word == "+=" {
            guard after.count == 1, let list = after[0].as(ArrayExprSyntax.self) else { return .unseen }
            return StorageUse(adds: list.elements.map { value($0.expression) })
        }
        if let word, Syntactic.compoundAssignments.contains(word) { return .unseen }
        let others = [i > 1 ? items[i - 2] : nil, after.first].compactMap { $0 }
        if others.contains(where: { $0.is(NilLiteralExprSyntax.self) }),
            [word, i > 0 ? items[i - 1].trimmedDescription : nil].contains(where: { $0 == "==" || $0 == "!=" }
            )
        {
            return StorageUse()
        }
        if i == items.count - 1, i == 2, items[1].is(AssignmentExprSyntax.self),
            let target = items[0].as(MemberAccessExprSyntax.self)
        {
            return StorageUse(takes: true, moves: true, movesTo: position(Syntax(target.declName)))
        }
        return .taken
    }

    /// `p.name` and `p.name(...)`.
    private func use(of m: MemberAccessExprSyntax) -> StorageUse {
        let name = m.declName.baseName.text
        let call = m.parent?.as(FunctionCallExprSyntax.self).flatMap {
            $0.calledExpression.id == m.id ? $0 : nil
        }
        if let call, ContainerMembers.locking.contains(name) {
            guard let body = Syntactic.onlyClosure(call) else { return .unseen }
            return use(inside: body)
        }
        if ContainerMembers.inspecting.contains(name) { return StorageUse() }
        if ContainerMembers.removing.contains(name), let call {
            return Syntactic.isDiscarded(ExprSyntax(call)) ? StorageUse() : .taken
        }
        if ContainerMembers.adding.contains(name), let call, let arg = call.arguments.first {
            if arg.label == nil { return StorageUse(adds: [value(arg.expression)]) }
            guard let list = arg.expression.as(ArrayExprSyntax.self) else { return .unseen }
            return StorageUse(adds: list.elements.map { value($0.expression) })
        }
        return ContainerMembers.reading.contains(name) ? .taken : .unseen
    }

    /// `p.withLock { $0 = value }`: what the body does with the value it is lent.
    private func use(inside body: ClosureExprSyntax) -> StorageUse {
        let mentions = LentValue.mentions(in: body)
        guard !mentions.shadowed else { return .unseen }
        var out = StorageUse()
        for m in mentions.found { out.merge(use(of: ExprSyntax(m))) }
        // A call in the body calls what the lock holds: it was taken out of the property.
        out.takes = out.takes || out.calls
        out.calls = false
        return out
    }
}

/// The mentions, in a closure, of its first parameter.
final class LentValue: SyntaxVisitor {
    private let name: String
    private let anonymous: Bool
    private(set) var found: [DeclReferenceExprSyntax] = []
    private(set) var shadowed = false

    private init(_ name: String) {
        self.name = name
        anonymous = name.hasPrefix("$")
        super.init(viewMode: .sourceAccurate)
    }

    static func mentions(in body: ClosureExprSyntax) -> LentValue {
        let v = LentValue(OrderFreedom.parameterNames(body).first ?? "$0")
        v.walk(body.statements)
        return v
    }

    override func visit(_ n: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        if !anonymous, OrderFreedom.parameterNames(n).contains(name) { shadowed = true }
        return anonymous ? .skipChildren : .visitChildren
    }
    override func visit(_ n: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
        if n.identifier.text == name { shadowed = true }
        return .visitChildren
    }
    override func visit(_ n: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        if n.baseName.text == name { found.append(n) }
        return .visitChildren
    }
}

extension Syntactic {
    /// The one closure a call takes, trailing or as an argument.
    static func onlyClosure(_ call: FunctionCallExprSyntax) -> ClosureExprSyntax? {
        let all =
            call.arguments.compactMap { $0.expression.as(ClosureExprSyntax.self) }
            + [call.trailingClosure].compactMap { $0 } + call.additionalTrailingClosures.map(\.closure)
        return all.count == 1 ? all[0] : nil
    }

    /// Whether the value of `e` goes nowhere: a statement of its own, or `_ = e`.
    static func isDiscarded(_ e: ExprSyntax) -> Bool {
        if let block = e.parent?.as(CodeBlockItemSyntax.self) {
            // The only expression of a body may be its result.
            return block.parent?.as(CodeBlockItemListSyntax.self).map {
                $0.count > 1 && $0.last?.id != block.id
            }
                ?? false
        }
        guard let seq = enclosingSequence(e), let first = seq.elements.first else { return false }
        return first.is(DiscardAssignmentExprSyntax.self)
    }

    /// The value of the operands `items`: one expression, `a ?? b` or `c ? a : b`.
    static func folded(_ items: [ExprSyntax], _ value: (ExprSyntax) -> ValueExpr) -> ValueExpr {
        guard let first = items.first else { return .unseen }
        if items.count == 1 { return value(first) }
        var parts: [ExprSyntax] = []
        for (i, e) in items.enumerated() {
            if let t = e.as(UnresolvedTernaryExprSyntax.self) {
                // `c ? a : b`: what stands before the question mark is a condition, unless it is a branch.
                parts = i == 1 ? [t.thenExpression] : parts + [t.thenExpression]
            } else if let op = e.as(BinaryOperatorExprSyntax.self) {
                guard op.operator.text == "??" else { return .unseen }
            } else if e.is(BinaryOperatorExprSyntax.self) || e.is(AssignmentExprSyntax.self) {
                return .unseen
            } else if !(i == 0 && items.count > 1 && items[1].is(UnresolvedTernaryExprSyntax.self)) {
                parts.append(e)
            }
        }
        return ValueExpr(either: parts.map(value))
    }
}
