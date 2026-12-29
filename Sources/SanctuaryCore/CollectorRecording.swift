import Foundation
import SwiftSyntax

/// Call, operator and annotation recording for `Collector`, split out to keep the visitor readable.
extension Collector {
    func parseAnnotations(_ attrs: AttributeListSyntax, into f: FuncInfo) {
        let names = attrs.compactMap { $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription }
        if names.contains(where: Self.sanctuaryAttributes.contains) {
            f.declared = nil  // an inner annotation replaces an outer one
            f.unchecked = nil
        }
        for case .attribute(let a) in attrs {
            let attrName = a.attributeName.trimmedDescription
            var args: [LabeledExprSyntax] = []
            if case .argumentList(let list) = a.arguments { args = Array(list) }
            if attrName == "Pure" || attrName == "Sanctuary.Pure" {
                f.declared = f.declared ?? []
                for arg in args { addUnchecked(arg, of: f) }
            } else if attrName == "Effects" || attrName == "Sanctuary.Effects" {
                var set = f.declared ?? []
                for arg in args {
                    if arg.label?.text == "unchecked" {
                        addUnchecked(arg, of: f)
                    } else {
                        addEffect(arg, to: &set, of: f)
                    }
                }
                f.declared = set
            }
        }
    }

    /// `unchecked: "reason"`: the body is not checked. An empty or non-literal reason is an error, and the
    /// function is then checked as usual.
    func addUnchecked(_ arg: LabeledExprSyntax, of f: FuncInfo) {
        guard arg.label?.text == "unchecked" else { return }
        let reason =
            arg.expression.as(StringLiteralExprSyntax.self)?.representedLiteralValue?
            .trimmingCharacters(in: .whitespaces) ?? ""
        if reason.isEmpty {
            f.annotationErrors.append((loc(arg), "'unchecked' requires a non-empty reason"))
        } else {
            f.unchecked = reason
        }
    }

    func addEffect(_ arg: LabeledExprSyntax, to set: inout Set<EffectName>, of f: FuncInfo) {
        if let m = arg.expression.as(MemberAccessExprSyntax.self) {
            set.insert(m.declName.baseName.text)
        } else {
            let text = arg.expression.trimmedDescription
            f.annotationErrors.append(
                (loc(arg), "unsupported @Effects argument '\(text)'; use a leading-dot effect such as .db"))
        }
    }

    /// `let f = { ... }` or `let f = g`: calling `f` is calling a value whose effects are charged where it
    /// is written. A `var`, or any other initialiser, stays an unknown callee.
    func noteLocalClosure(_ n: PatternBindingSyntax) {
        guard let f = funcStack.last, let id = n.pattern.as(IdentifierPatternSyntax.self),
            let decl = n.parent?.parent?.as(VariableDeclSyntax.self),
            decl.bindingSpecifier.tokenKind == .keyword(.let), let value = n.initializer?.value,
            Syntactic.isFunctionValue(value)
        else { return }
        let name = id.identifier.text
        if value.is(ClosureExprSyntax.self) || value.is(KeyPathExprSyntax.self) {
            f.localClosures.insert(name)
        } else if let d = value.as(DeclReferenceExprSyntax.self) {
            f.localFuncRefs[name] = (d.baseName.text, nil)
        } else if let m = value.as(MemberAccessExprSyntax.self) {
            f.localFuncRefs[name] = (m.declName.baseName.text, Syntactic.qualifierName(m.base))
        }
    }

    /// A name used as a value: an operator (`reduce(0, +)`) or a function (`g(f)`, `let h = f`).
    func addValueRef(_ n: DeclReferenceExprSyntax, name: String, in f: FuncInfo) {
        if Syntactic.isOperatorName(name) {
            for arity in [1, 2] { addOperator(n.baseName, arity: arity, at: n) }
            return
        }
        let labels = n.argumentNames.map { Array($0.arguments.map { $0.name.text }) }
        f.calls.append(
            CallSite(
                loc: loc(n), kind: .bare, qualifier: nil, name: name, labels: nil, display: name,
                valueRef: true, refLabels: labels))
    }

    func addOperator(_ token: TokenSyntax, arity: Int, at node: some SyntaxProtocol) {
        guard let f = funcStack.last else { return }
        f.calls.append(
            CallSite(
                loc: loc(node), kind: .op, qualifier: nil, name: token.text,
                labels: Array(repeating: "_", count: arity), display: token.text))
    }

    /// A call the syntax implies (a literal's initialiser, `appendInterpolation`): source declarations only.
    func addImplicitCall(
        _ name: String, _ labels: [String], _ what: String, at n: some SyntaxProtocol, in f: FuncInfo
    ) {
        f.calls.append(
            CallSite(
                loc: loc(n), kind: .member, qualifier: nil, name: name, labels: labels, display: what,
                sourceOnly: true))
    }

    /// `for x in s`: the loop variable is an element of `s`.
    func noteLoop(_ n: ForStmtSyntax, in f: FuncInfo) {
        let shape = Syntactic.shape(n.sequence)
        let body = OrderFreedom.commutes(n)
        f.loops.append(
            Loop(
                loc: loc(n.inKeyword), sequence: shape, nameLoc: value(n.sequence).nameLoc,
                isAsync: n.awaitKeyword != nil, orderFree: body != nil, sums: body ?? []))
        if let id = n.pattern.as(IdentifierPatternSyntax.self) {
            f.bindings[id.identifier.text, default: []].append(.element(shape))
            f.constants.insert(id.identifier.text)
        }
    }

    func addCallback(_ kind: CallbackKind, _ display: String, at n: some SyntaxProtocol, in f: FuncInfo) {
        f.calls.append(
            CallSite(
                loc: loc(n), kind: .member, qualifier: nil, name: "", labels: [], display: display,
                callback: kind))
    }

    func record(call n: FunctionCallExprSyntax, in f: FuncInfo) {
        let labels = Syntactic.callLabels(n)
        let callee = Syntactic.unwrappedCallee(n)
        let sig = Syntactic.signature(labels)
        let here = loc(n.calledExpression)
        if let d = callee.as(DeclReferenceExprSyntax.self) {
            f.calls.append(
                CallSite(
                    loc: here, kind: .bare, qualifier: nil, name: d.baseName.text, labels: labels,
                    display: d.baseName.text + sig, nameLoc: loc(d), args: callArgs(n)))
        } else if let m = callee.as(MemberAccessExprSyntax.self) {
            let q = Syntactic.qualifierName(m.base)
            let name = m.declName.baseName.text
            f.calls.append(
                CallSite(
                    loc: here, kind: .member, qualifier: q, name: name, labels: labels,
                    display: (q.map { "\($0).\(name)" } ?? ".\(name)") + sig, nameLoc: loc(m.declName),
                    implicitMember: m.base == nil, decodes: Syntactic.decodedType(n, name: name),
                    args: callArgs(n), callsValue: Syntactic.callsValue(n)))
        } else if callee.is(ArrayExprSyntax.self) || callee.is(DictionaryExprSyntax.self)
            || callee.is(ClosureExprSyntax.self)
        {
            // `[Int]()`, `[K: V]()`: pure constructors. Immediately-applied closures are
            // analysed in place because the visitor descends into their bodies.
        } else {
            f.calls.append(
                CallSite(
                    loc: here, kind: .bare, qualifier: nil, name: "<expression>", labels: labels,
                    display: "(\(callee.trimmedDescription.prefix(30)))" + sig,
                    nameLoc: n.leftParen.map { loc($0) } ?? here, callee: value(callee)))
        }
    }
}
