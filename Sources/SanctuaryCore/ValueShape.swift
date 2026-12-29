import SwiftSyntax

/// What the syntax shows about the type of an expression, before the declarations it names are known.
/// `Solver.typeText` turns it into the type as written (`Set<Int>`, `[String]`, `Box`).
enum ValueShape: Equatable {
    /// A type written in the source: an annotation, a constructor call, or a literal's default type.
    case type(String)
    /// A bare name: a local, a parameter, a property of the enclosing type or a global.
    case name(String)
    indirect case member(ValueShape, String)
    /// A call of a function or method; the base is nil for a bare call.
    indirect case call(ValueShape?, String)
    /// An element of a collection: a subscript, or the variable of a `for` loop.
    indirect case element(ValueShape)
    case unknown

    /// The leftmost name the value is reached through (`a` in `a.b.c`), nil for a call or a literal.
    var root: String? {
        switch self {
        case .name(let n): return n
        case .member(let base, _): return base.root
        case .element(let base): return base.root
        case .type, .call, .unknown: return nil
        }
    }
}

extension Syntactic {
    /// The shape of `e`, read through parentheses, `try`, `await`, `!` and `?`.
    static func shape(_ e: ExprSyntax) -> ValueShape {
        if let inner = transparentOperand(e) { return shape(inner) }
        if let literal = literalType(e) { return .type(literal) }
        if let d = e.as(DeclReferenceExprSyntax.self) { return .name(d.baseName.text) }
        if let m = e.as(MemberAccessExprSyntax.self) {
            guard let base = m.base else { return .unknown }
            return .member(shape(base), m.declName.baseName.text)
        }
        if let s = e.as(SubscriptCallExprSyntax.self) {
            return s.arguments.first?.label == nil ? .element(shape(s.calledExpression)) : .unknown
        }
        if let c = e.as(FunctionCallExprSyntax.self) { return callShape(c) }
        if let s = e.as(SequenceExprSyntax.self) { return sequenceShape(Array(s.elements)) }
        return .unknown
    }

    /// The expression that `e` has the value of: without `try`, `await`, `!`, `?`, ownership words and parentheses.
    static func passedThrough(_ e: ExprSyntax) -> ExprSyntax? {
        e.is(InOutExprSyntax.self) || e.as(TupleExprSyntax.self)?.elements.first?.label != nil
            ? nil : transparentOperand(e)
    }

    /// `T(...)`: the expression makes a new value.
    static func constructs(_ e: ExprSyntax) -> Bool {
        if let inner = transparentOperand(e) { return constructs(inner) }
        guard e.is(FunctionCallExprSyntax.self), case .type = shape(e) else { return false }
        return true
    }

    private static func transparentOperand(_ e: ExprSyntax) -> ExprSyntax? {
        if let t = e.as(TryExprSyntax.self) { return t.expression }
        if let a = e.as(AwaitExprSyntax.self) { return a.expression }
        if let f = e.as(ForceUnwrapExprSyntax.self) { return f.expression }
        if let o = e.as(OptionalChainingExprSyntax.self) { return o.expression }
        if let i = e.as(InOutExprSyntax.self) { return i.expression }
        if let c = e.as(ConsumeExprSyntax.self) { return c.expression }
        if let c = e.as(CopyExprSyntax.self) { return c.expression }
        if let t = e.as(TupleExprSyntax.self), t.elements.count == 1 { return t.elements.first?.expression }
        return nil
    }

    private static func literalType(_ e: ExprSyntax) -> String? {
        switch e.kind {
        case .arrayExpr: return "[_]"
        case .dictionaryExpr: return "[_: _]"
        case .stringLiteralExpr: return "String"
        case .integerLiteralExpr: return "Int"
        case .floatLiteralExpr: return "Double"
        case .booleanLiteralExpr: return "Bool"
        default: return nil
        }
    }

    private static func callShape(_ c: FunctionCallExprSyntax) -> ValueShape {
        let callee = unwrappedCallee(c)
        if callee.is(ArrayExprSyntax.self) || callee.is(DictionaryExprSyntax.self) {
            return .type(callee.trimmedDescription)
        }
        let written = c.calledExpression.trimmedDescription
        if let d = callee.as(DeclReferenceExprSyntax.self) {
            return d.baseName.text.first?.isUppercase == true ? .type(written) : .call(nil, d.baseName.text)
        }
        guard let m = callee.as(MemberAccessExprSyntax.self) else { return .unknown }
        let name = m.declName.baseName.text
        // `Outer.Inner(...)` and `T.init(...)` construct a value.
        if name.first?.isUppercase == true { return .type(written) }
        guard let base = m.base else { return .unknown }
        if name == "init", qualifierName(base)?.first?.isUppercase == true {
            return .type(base.trimmedDescription)
        }
        return .call(shape(base), name)
    }

    private static func sequenceShape(_ items: [ExprSyntax]) -> ValueShape {
        if let cast = items.dropFirst().first(where: { $0.is(UnresolvedAsExprSyntax.self) }),
            let i = items.firstIndex(of: cast), i + 1 < items.count,
            let t = items[i + 1].as(TypeExprSyntax.self)
        {
            return .type(t.type.trimmedDescription)
        }
        let operators = items.compactMap { $0.as(BinaryOperatorExprSyntax.self)?.operator.text }
        if operators.contains("..<") || operators.contains("...") { return .type("Range<Int>") }
        if operators == ["??"], let first = items.first { return shape(first) }
        let comparisons: Set<String> = ["==", "!=", "<", ">", "<=", ">=", "&&", "||", "===", "!=="]
        if !comparisons.isDisjoint(with: operators) { return .type("Bool") }
        if items.contains(where: { $0.is(UnresolvedTernaryExprSyntax.self) }) {
            let branches = items.compactMap { $0.as(UnresolvedTernaryExprSyntax.self)?.thenExpression }
            let shapes = (branches + items.suffix(1)).map(shape)
            return shapes.dropFirst().allSatisfy { $0 == shapes[0] } ? shapes[0] : .unknown
        }
        return .unknown
    }
}

/// A type as written in the source, reduced to what the analysis asks about it.
enum TypeText {
    /// The type without `inout`, ownership words, `any`, `some`, attributes, optionals and module prefixes.
    static func core(_ text: String) -> String {
        var s = Substring(text.trimmingWhitespace)
        let words = [
            "inout ", "borrowing ", "consuming ", "sending ", "isolated ", "__owned ", "__shared ", "any ",
            "some ", "@escaping ", "@Sendable ", "@autoclosure ", "Swift.", "Foundation.",
        ]
        while let w = words.first(where: { s.hasPrefix($0) }) { s = s.dropFirst(w.count) }
        while let last = s.last, last == "?" || last == "!" { s = s.dropLast() }
        if s.hasPrefix("Optional<"), s.hasSuffix(">") { return core(String(s.dropFirst(9).dropLast())) }
        if s.hasPrefix("("), s.hasSuffix(")"), topLevel(s.dropFirst().dropLast(), ",") == nil,
            !s.contains("->")
        {
            return core(String(s.dropFirst().dropLast()))
        }
        return String(s)
    }

    /// The text before and after the first `separator` outside brackets; nil when there is none.
    static func topLevel(_ s: Substring, _ separator: Character) -> (Substring, Substring)? {
        var depth = 0
        for i in s.indices {
            switch s[i] {
            case "[", "(", "<": depth += 1
            case "]", ")", ">": depth -= 1
            case separator where depth == 0: return (s[..<i], s[s.index(after: i)...])
            default: break
            }
        }
        return nil
    }

    /// `Box` of `Module.Box<Int>`.
    static func simpleName(_ text: String) -> String {
        let head = core(text).prefix { $0 != "<" }
        return String(head.split(separator: ".").last ?? head)
    }

    /// A collection whose iteration order changes between runs: `Set`, `Dictionary` and their views, and a task
    /// group, which gives its children's results as they finish.
    static func isUnordered(_ text: String) -> Bool {
        let s = core(text)
        if s.hasPrefix("["), s.hasSuffix("]") { return topLevel(s.dropFirst().dropLast(), ":") != nil }
        let owner = s.prefix { $0 != "<" }
        return [
            "Set", "Dictionary", "NSSet", "NSDictionary", "NSCountedSet", "NSMutableSet", "TaskGroup",
            "ThrowingTaskGroup",
        ].contains(owner)
            || s.hasPrefix("Dictionary<") || s == "NSMutableDictionary"
    }

    /// `keys` and `values` of a dictionary type, as unordered collections of what they hold.
    static func view(_ name: String, of dictionary: String) -> String {
        var inner = Substring(core(dictionary))
        inner = inner.hasPrefix("Dictionary<") ? inner.dropFirst(11).dropLast() : inner.dropFirst().dropLast()
        guard let (key, value) = topLevel(inner, dictionary.contains("Dictionary<") ? "," : ":") else {
            return "Set<_>"
        }
        return "Set<\(String(name == "keys" ? key : value).trimmingWhitespace)>"
    }

    /// The element type of a collection type, when the text shows it.
    static func element(_ text: String) -> String? {
        let s = core(text)
        if s.hasPrefix("["), s.hasSuffix("]") {
            let inner = s.dropFirst().dropLast()
            let element = topLevel(inner, ":")?.1 ?? inner
            let trimmed = String(element).trimmingWhitespace
            return trimmed == "_" ? nil : trimmed
        }
        for owner in ["Set<", "Array<", "ArraySlice<", "ContiguousArray<"]
        where s.hasPrefix(owner) && s.hasSuffix(">") {
            return String(s.dropFirst(owner.count).dropLast())
        }
        return s.hasPrefix("Range<") || s.hasPrefix("ClosedRange<") ? "Int" : nil
    }

    /// `Int`, `UInt8`: adding them up gives the same in any order.
    static func isInteger(_ text: String) -> Bool {
        let digits = core(text).drop { $0.isLetter }
        return ["Int", "UInt"].contains(String(core(text).prefix { $0.isLetter }))
            && digits.allSatisfy(\.isNumber)
    }

    /// Every type name in the text: `[String: Box?]` names `String` and `Box`.
    static func names(in text: String) -> [String] {
        text.split { !($0.isLetter || $0.isNumber || $0 == "_") }.map(String.init)
    }

    /// Pointer types, whose every use is `unsafe`.
    static func isPointer(_ text: String) -> Bool {
        let s = simpleName(text)
        return s.hasPrefix("Unsafe") && (s.hasSuffix("Pointer")) || s == "Unmanaged" || s == "OpaquePointer"
    }
}

extension String {
    var trimmingWhitespace: String {
        String(drop { $0.isWhitespace }.reversed().drop { $0.isWhitespace }.reversed())
    }
}
