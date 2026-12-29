import SwiftSyntax

/// Uses of a set or dictionary whose result is the same in every order (design decision 26).
///
/// Two shapes are recognised, and everything else that reads the order is reported:
/// - a chain that ends where order no longer matters: `names.map { ... }.sorted()`, `Set(d.values)`;
/// - a loop whose body only files each element under its own key, adds to a set, counts or sums integers.
enum OrderFreedom {
    /// Members whose result does not depend on the order of the receiver.
    private static let sinks: Set<String> = [
        "sorted", "isEmpty", "count", "contains", "min", "max", "allSatisfy",
    ]
    /// Members that keep the elements and their (unknown) order.
    private static let carriers: Set<String> = ["map", "compactMap", "flatMap", "filter", "lazy", "reversed"]
    /// Calls whose argument's order is lost.
    private static let sinkCalls: Set<String> = [
        "Set", "Dictionary", "union", "formUnion", "intersection", "formIntersection", "subtracting",
        "subtract",
        "symmetricDifference", "isSubset", "isSuperset", "isDisjoint", "isStrictSubset", "isStrictSuperset",
    ]
    private static let mutators: Set<String> = [
        "append", "insert", "remove", "removeFirst", "removeLast", "removeAll", "removeValue", "update",
        "updateValue", "popFirst", "popLast", "formUnion", "subtract", "formIntersection", "next", "toggle",
    ]

    // MARK: chains

    /// Whether the list `list` (made from a set or dictionary) goes straight to a place that ignores its order.
    static func isWashed(_ list: some ExprSyntaxProtocol) -> Bool {
        guard let parent = list.parent else { return false }
        if parent.is(TryExprSyntax.self) || parent.is(OptionalChainingExprSyntax.self)
            || parent.is(ForceUnwrapExprSyntax.self) || parent.is(AwaitExprSyntax.self),
            let e = parent.as(ExprSyntax.self)
        {
            return isWashed(e)
        }
        if let member = parent.as(MemberAccessExprSyntax.self), member.base?.id == list.id {
            return isWashed(member: member)
        }
        guard let arg = parent.as(LabeledExprSyntax.self), let holder = arg.parent?.parent else {
            return false
        }
        if let t = holder.as(TupleExprSyntax.self) { return t.elements.count == 1 && isWashed(t) }
        guard let call = holder.as(FunctionCallExprSyntax.self) else { return false }
        let callee = Collector.calleeName(call)
        if sinkCalls.contains(callee) { return true }
        return callee == "Array" && call.arguments.count == 1 && isWashed(call)
    }

    private static func isWashed(member: MemberAccessExprSyntax) -> Bool {
        let name = member.declName.baseName.text
        let call = member.parent?.as(FunctionCallExprSyntax.self).flatMap {
            $0.calledExpression.id == member.id ? $0 : nil
        }
        if let call, keepsState(call) { return false }
        if sinks.contains(name) { return call.map { !leavesTies($0, name) } ?? true }
        guard carriers.contains(name) else { return false }
        return call.map { isWashed($0) } ?? isWashed(member)
    }

    /// `sorted { $0.score < $1.score }`: elements with the same score stay in the order they came in, and `min` and
    /// `max` return the first of them. Only a comparison of whole elements, or of a dictionary's keys, has no ties.
    static func leavesTies(_ call: FunctionCallExprSyntax, _ name: String) -> Bool {
        guard ["sorted", "min", "max"].contains(name) else { return false }
        guard let order = call.arguments.first?.expression ?? call.trailingClosure.map(ExprSyntax.init) else {
            return false
        }
        if ["<", ">"].contains(order.trimmedDescription) { return false }
        guard let closure = order.as(ClosureExprSyntax.self), let last = lastComparison(closure.statements),
            let (left, op, right) = triple(last), ["<", ">"].contains(op)
        else { return true }
        let names = parameterNames(closure)
        guard names.count == 2 else { return true }
        let base = call.calledExpression.as(MemberAccessExprSyntax.self)?.base
        // A key is unique among the entries of a dictionary, and no longer once `map` made other values of them.
        let unique = base.map { !isMapped($0) } ?? false ? ["", ".key"] : [""]
        for (a, b) in [(names[0], names[1]), (names[1], names[0])] {
            for suffix in unique where compares(left, a + suffix) && compares(right, b + suffix) {
                return false
            }
        }
        return true
    }

    /// The comparison that decides when all the earlier ones find no difference: the end of a chain of
    /// `if a.x != b.x { return a.x < b.x }` or `a.x != b.x ? a.x < b.x : ...`. Nil for any other shape.
    private static func lastComparison(_ body: CodeBlockItemListSyntax) -> [ExprSyntax]? {
        guard let last = body.last else { return nil }
        for item in body.dropLast() {
            guard let i = item.item.as(ExpressionStmtSyntax.self)?.expression.as(IfExprSyntax.self),
                i.elseBody == nil,
                i.conditions.count == 1, case .expression(let condition)? = i.conditions.first?.condition,
                let different = condition.as(SequenceExprSyntax.self),
                let branch = i.body.statements.first, i.body.statements.count == 1,
                let result = value(of: branch), decides(Array(different.elements), then: result)
            else { return nil }
        }
        guard var items = value(of: last) else { return nil }
        while let t = items.firstIndex(where: { $0.is(UnresolvedTernaryExprSyntax.self) }) {
            guard
                let then = items[t].as(UnresolvedTernaryExprSyntax.self)?.thenExpression.as(
                    SequenceExprSyntax.self),
                decides(Array(items[..<t]), then: Array(then.elements))
            else { return nil }
            items.removeFirst(t + 1)
        }
        return items
    }

    private static func value(of item: CodeBlockItemSyntax) -> [ExprSyntax]? {
        let e = item.item.as(ReturnStmtSyntax.self)?.expression ?? item.item.as(ExprSyntax.self)
        return e?.as(SequenceExprSyntax.self).map { Array($0.elements) }
    }

    /// `a != b` followed by `a < b`: one of the two orders holds whenever the branch runs.
    private static func decides(_ condition: [ExprSyntax], then branch: [ExprSyntax]) -> Bool {
        guard let (a, not, b) = triple(condition), let (c, op, d) = triple(branch), not == "!=",
            ["<", ">"].contains(op)
        else { return false }
        return Set([text(a), text(b)]) == Set([text(c), text(d)])
    }

    private static func text(_ items: [ExprSyntax]) -> String {
        items.map(\.trimmedDescription).joined(separator: " ")
    }

    /// The operands around the one comparison in `items`; nil when there is none, or a second or logical operator.
    private static func triple(_ items: [ExprSyntax]) -> ([ExprSyntax], String, [ExprSyntax])? {
        let operators = items.map { $0.as(BinaryOperatorExprSyntax.self)?.operator.text }
        let other = operators.filter { $0 != nil && !["+", "-", "*", "/", "%"].contains($0) }
        guard other.count == 1, let i = operators.firstIndex(of: other[0]), let op = other[0] else {
            return nil
        }
        return (Array(items[..<i]), op, Array(items[(i + 1)...]))
    }

    /// Whether `e` is `wanted`, or a tuple with it as an element: `($0.value, $0.key)`.
    private static func compares(_ side: [ExprSyntax], _ wanted: String) -> Bool {
        guard side.count == 1, let e = side.first else { return false }
        if e.trimmedDescription == wanted { return true }
        return e.as(TupleExprSyntax.self)?.elements.contains { $0.expression.trimmedDescription == wanted }
            ?? false
    }

    private static func isMapped(_ e: ExprSyntax) -> Bool {
        if let call = e.as(FunctionCallExprSyntax.self) { return isMapped(call.calledExpression) }
        guard let m = e.as(MemberAccessExprSyntax.self), let base = m.base else { return false }
        return ["map", "compactMap", "flatMap", "values"].contains(m.declName.baseName.text) || isMapped(base)
    }

    static func parameterNames(_ closure: ClosureExprSyntax) -> [String] {
        switch closure.signature?.parameterClause {
        case .simpleInput(let list): return list.map(\.name.text)
        case .parameterClause(let clause):
            return clause.parameters.map { ($0.secondName ?? $0.firstName).text }
        case nil: return ["$0", "$1"]
        }
    }

    /// Whether a closure passed to `call` changes something outside itself: then each element sees what the earlier
    /// ones did, and the order matters (`filter { seen.insert($0).inserted }`).
    static func keepsState(_ call: FunctionCallExprSyntax) -> Bool {
        let closures =
            call.arguments.compactMap { $0.expression.as(ClosureExprSyntax.self) }
            + [call.trailingClosure].compactMap { $0 } + call.additionalTrailingClosures.map(\.closure)
        return closures.contains { changesOutside($0) }
    }

    private static func changesOutside(_ closure: ClosureExprSyntax) -> Bool {
        let scan = MutationScan(viewMode: .sourceAccurate)
        scan.walk(closure.statements)
        return !scan.targets.subtracting(scan.declared).isEmpty
    }

    /// The names a piece of code assigns to or calls a mutating method on, and the names it declares.
    private final class MutationScan: SyntaxVisitor {
        var targets: Set<String> = []
        var declared: Set<String> = []

        override func visit(_ n: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
            let items = Array(n.elements)
            for (i, e) in items.enumerated() where i > 0 {
                let op = e.as(BinaryOperatorExprSyntax.self)?.operator.text ?? ""
                if e.is(AssignmentExprSyntax.self) || Syntactic.compoundAssignments.contains(op) {
                    note(items[i - 1])
                }
            }
            return .visitChildren
        }
        override func visit(_ n: InOutExprSyntax) -> SyntaxVisitorContinueKind {
            note(n.expression)
            return .visitChildren
        }
        override func visit(_ n: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
            if mutators.contains(n.declName.baseName.text), let base = n.base { note(base) }
            return .visitChildren
        }
        override func visit(_ n: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
            declared.insert(n.identifier.text)
            return .visitChildren
        }
        private func note(_ e: ExprSyntax) {
            if let root = Syntactic.shape(e).root { targets.insert(root) }
        }
    }

    // MARK: loops

    /// The sums that the body of `for key in set` or `for (key, value) in dictionary` adds to, when it does the same
    /// in any order provided that they are integers; nil when it does not.
    static func commutes(_ loop: ForStmtSyntax) -> [ValueShape]? {
        let keys = Set([keyName(loop.pattern)].compactMap { $0 })
        return BodyCheck(keys: keys).allows(loop.body.statements, whereClause: loop.whereClause?.condition)
    }

    /// `dictionary.reduce(into: [:]) { out, pair in out[pair.key] = ... }`.
    static func commutes(reduceInto call: FunctionCallExprSyntax) -> Bool {
        guard let closure = call.trailingClosure, call.arguments.first?.label?.text == "into" else {
            return false
        }
        let names = parameterNames(closure)
        guard names.count == 2 else { return false }
        let check = BodyCheck(keys: [names[1], names[1] + ".key"])
        guard let sums = check.allows(closure.statements, whereClause: nil) else { return false }
        guard !sums.isEmpty else { return true }
        // The sums are the accumulator or its values, whose type the initial value shows: `into: 0`.
        guard let start = call.arguments.first?.expression, case .type(let type) = Syntactic.shape(start)
        else {
            return false
        }
        return TypeText.isInteger(type) || TypeText.element(type).map(TypeText.isInteger) ?? false
    }

    private static func keyName(_ pattern: PatternSyntax) -> String? {
        if let id = pattern.as(IdentifierPatternSyntax.self) { return id.identifier.text }
        guard let t = pattern.as(TuplePatternSyntax.self), t.elements.count == 2 else { return nil }
        return t.elements.first?.pattern.as(IdentifierPatternSyntax.self)?.identifier.text
    }

    /// Accepts the statements that commute: `out[key] = value`, `set.insert(x)`, `n += 1`, and conditions, bindings
    /// and `continue` around them. A target is never read, and nothing ends the loop early, because then the order
    /// would show; `try` is not accepted for the same reason (the order picks the error).
    private final class BodyCheck {
        let keys: Set<String>
        private var targets: Set<String> = []
        private var reads: [SyntaxProtocol] = []
        private var sums: [ValueShape] = []

        init(keys: Set<String>) { self.keys = keys }

        /// The sums the body adds to; nil when the order shows in another way.
        func allows(_ body: CodeBlockItemListSyntax, whereClause: ExprSyntax?) -> [ValueShape]? {
            if let whereClause { reads.append(whereClause) }
            guard check(body) else { return nil }
            let names = Names(viewMode: .sourceAccurate)
            for r in reads { names.walk(Syntax(r)) }
            return !names.sensitive && names.found.isDisjoint(with: targets) ? sums : nil
        }

        private func check(
            _ body: CodeBlockItemListSyntax
        ) -> Bool {
            for item in body {
                guard check(item.item) else { return false }
            }
            return true
        }

        private func check(
            _ item: CodeBlockItemSyntax.Item
        ) -> Bool {
            let node: Syntax
            switch item {
            case .decl(let d): node = Syntax(d)
            case .stmt(let s): node = Syntax(s)
            case .expr(let e): node = Syntax(e)
            }
            if let d = node.as(VariableDeclSyntax.self) {
                reads.append(d)
                return d.bindingSpecifier.tokenKind == .keyword(.let)
            }
            if node.is(ContinueStmtSyntax.self) { return true }
            if let g = node.as(GuardStmtSyntax.self) {
                reads.append(g.conditions)
                return check(g.body.statements)
            }
            let inner = node.as(ExpressionStmtSyntax.self)?.expression ?? node.as(ExprSyntax.self)
            guard let e = inner else { return false }
            if let i = e.as(IfExprSyntax.self) { return check(i) }
            if let s = e.as(SequenceExprSyntax.self) { return check(Array(s.elements)) }
            return check(insertion: e)
        }

        private func check(
            _ i: IfExprSyntax
        ) -> Bool {
            reads.append(i.conditions)
            guard check(i.body.statements) else { return false }
            switch i.elseBody {
            case .codeBlock(let b): return check(b.statements)
            case .ifExpr(let next): return check(next)
            case nil: return true
            }
        }

        /// `out[key] = value` and `n += 1`.
        private func check(
            _ items: [ExprSyntax]
        ) -> Bool {
            guard items.count >= 3 else { return false }
            if items[1].is(AssignmentExprSyntax.self), let s = items[0].as(SubscriptCallExprSyntax.self),
                s.arguments.count == 1, let index = s.arguments.first?.expression,
                keys.contains(index.trimmedDescription), let root = Syntactic.shape(items[0]).root
            {
                targets.insert(root)
                reads += items.dropFirst(2).map { $0 as SyntaxProtocol }
                return true
            }
            guard ["+=", "-=", "&+=", "&-=", "|=", "&=", "^="].contains(items[1].trimmedDescription),
                let root = Syntactic.shape(items[0]).root
            else { return false }
            targets.insert(root)
            // Adding the same number each time needs no more; a sum of different numbers has to be exact.
            if items.count > 3 || !items[2].is(IntegerLiteralExprSyntax.self) {
                sums.append(Self.summed(items[0]))
                reads += items.dropFirst(2).map { $0 as SyntaxProtocol }
            }
            if let s = items[0].as(SubscriptCallExprSyntax.self) { reads.append(s.arguments) }
            return true
        }

        /// What `n` or `counts[key, default: 0]` is.
        private static func summed(_ e: ExprSyntax) -> ValueShape {
            guard let s = e.as(SubscriptCallExprSyntax.self) else { return Syntactic.shape(e) }
            return .element(Syntactic.shape(s.calledExpression))
        }

        /// `set.insert(x)` and `set.formUnion(xs)` with the result unused. An array's `insert` takes a label.
        private func check(
            insertion e: ExprSyntax
        ) -> Bool {
            guard let call = e.as(FunctionCallExprSyntax.self), call.trailingClosure == nil,
                let m = call.calledExpression.as(MemberAccessExprSyntax.self),
                ["insert", "formUnion"].contains(m.declName.baseName.text), call.arguments.count == 1,
                let argument = call.arguments.first, argument.label == nil,
                let root = m.base.flatMap({ Syntactic.shape($0).root })
            else { return false }
            targets.insert(root)
            reads.append(argument)
            return true
        }
    }

    /// The names code reads, and whether it does anything that shows the order by itself.
    private final class Names: SyntaxVisitor {
        var found: Set<String> = []
        var sensitive = false

        override func visit(_ n: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
            found.insert(n.baseName.text)
            return .visitChildren
        }
        override func visit(_ n: TryExprSyntax) -> SyntaxVisitorContinueKind {
            if n.questionOrExclamationMark?.tokenKind != .postfixQuestionMark { sensitive = true }
            return .visitChildren
        }
        override func visit(_ n: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
            if changesOutside(n) { sensitive = true }
            return .visitChildren
        }
        override func visit(_ n: InOutExprSyntax) -> SyntaxVisitorContinueKind {
            sensitive = true
            return .visitChildren
        }
        override func visit(_ n: AwaitExprSyntax) -> SyntaxVisitorContinueKind {
            sensitive = true
            return .visitChildren
        }
    }
}

extension Collector {
    /// Notes the calls whose order-dependent result goes where order does not matter, and those whose closure keeps
    /// state between elements.
    func noteOrder(of call: FunctionCallExprSyntax) {
        let callee = Syntactic.unwrappedCallee(call)
        let name = callee.as(MemberAccessExprSyntax.self)?.declName ?? callee.as(DeclReferenceExprSyntax.self)
        guard let name else { return }
        let key = LocKey(loc(name))
        if OrderFreedom.leavesTies(call, name.baseName.text)
            || (OrderFreedom.keepsState(call) && !OrderFreedom.commutes(reduceInto: call))
        {
            facts.statefulCalls.insert(key)
        } else if OrderFreedom.isWashed(call)
            || (name.baseName.text == "reduce" && (OrderFreedom.commutes(reduceInto: call) || addsUp(call)))
        {
            facts.orderFreeUses.insert(key)
        }
    }

    /// `reduce(0, +)`: a sum is the same in any order, for integers (`Solver.isIntegerSum` checks the element type).
    private func addsUp(_ call: FunctionCallExprSyntax) -> Bool {
        guard call.arguments.count == 2, call.trailingClosure == nil, let last = call.arguments.last,
            ["+", "&+", "max", "min"].contains(last.expression.trimmedDescription),
            let m = call.calledExpression.as(MemberAccessExprSyntax.self), let base = m.base
        else { return false }
        facts.sums[LocKey(loc(m.declName))] = Syntactic.shape(base)
        return false
    }
}
