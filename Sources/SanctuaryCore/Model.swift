public struct SourceLoc: Sendable, Hashable, Codable {
    public var file: String
    public var line: Int
    public var column: Int
}

enum CallKind { case bare, member, op }

enum Access { case read, write, readWrite }

/// A syntactic read or write of a name that may be a computed property, subscript or stored property
/// with an initialiser or observers.
struct PropRef {
    var loc: SourceLoc
    var name: String
    /// Receiver: a type name, `self`/`Self`, or another simple identifier. nil for a bare name.
    var qualifier: String?
    var access: Access
    var display: String
    /// Argument labels for subscripts (`"_"` unlabeled, `"*"` trailing closure); nil for properties.
    var labels: [String]?
    /// A plain identifier with no receiver.
    var bare = false
}

struct CallSite {
    var loc: SourceLoc
    var kind: CallKind
    /// Simple identifier receiver (`Date` in `Date.now`), when there is one.
    var qualifier: String?
    var name: String
    /// nil for plain references such as `Date.now`; `"_"` for unlabeled arguments,
    /// `"*"` for trailing closures (which match any parameter label).
    var labels: [String]?
    /// Source text used in diagnostics, e.g. `Date()`.
    var display: String
    /// Calls that are certainly pure and need no lookup (array literals, closures).
    var alwaysPure = false
    /// A call the syntax implies (`for await` runs `makeAsyncIterator()` and `next()`): resolved to
    /// source candidates only, never to an unknown callee.
    var sourceOnly = false
    /// A reference to a function used as a value (`g(f)`, `let h = f`, `xs.map(self.f)`): the function's
    /// effects count here, where the value is made, because that is the one place the syntax shows.
    var valueRef = false
    /// Labels of `f(a:b:)` written without a call, when the reference names them.
    var refLabels: [String]?
    /// A call the syntax implies for framework code (`for` loop, string interpolation): resolved to source
    /// implementations only.
    var callback: CallbackKind?
    /// Position of the callee name token (where the index records the occurrence); calls only.
    var nameLoc: SourceLoc?
    /// A member call with no receiver (`.name(...)`): Swift looks the name up among the static members and
    /// enum cases of the contextual type, never among instance methods.
    var implicitMember = false
    /// `decode(T.self)` and `decodeIfPresent(T.self)`: the type decoded, when the argument spells it.
    var decodes: String?
    /// The argument expressions, parallel to `labels`; empty for a reference.
    var args: [ValueExpr] = []
    var isReference: Bool { labels == nil }
}

struct ParamInfo {
    var label: String
    var hasDefault: Bool
    var variadic: Bool
    /// The default value, as written.
    var defaultValue: ValueExpr?
    /// Where the parameter's internal name is declared: the index records the parameter there.
    var nameLoc: SourceLoc?
}

/// An expression that produces a function value, as written: an assigned value, an argument or a default.
struct ValueExpr {
    enum Kind {
        case closure, nilLiteral
        /// A bare name or a member reference: a function, a parameter or a variable; the index says which.
        case name
        case other
    }
    var kind: Kind
    var region: SourceRegion
    /// The name token, which is where the index records the symbol.
    var nameLoc: SourceLoc?
}

/// A stored property: what the checker needs to see every value its closure may hold (StoredClosures.swift).
struct StoredProp {
    var name: String
    var nameLoc: SourceLoc
    var typePath: String
    var inStruct: Bool
    var isLet: Bool
    var isStatic: Bool
    /// Stored, with no accessors, wrapper or `lazy`.
    var plain: Bool
    /// Writes are confined to the file: `private`, `fileprivate`, or a setter that is.
    var writesInFile: Bool
    var optionalType: Bool
    var initializer: ValueExpr?
}

enum FuncKind {
    case function, initializer, requirement
    /// Accessors, stored-property initialisers and `deinit` are call-graph nodes too.
    case getter, setter, observer, propertyInit, deinitializer
    /// A closure or function value that a stored property may hold (StoredClosures.swift): no body of its own,
    /// it takes the effects of the sites written inside it.
    case closureValue

    var isAccessor: Bool { self == .getter || self == .setter || self == .observer || self == .propertyInit }
}

final class FuncInfo {
    let id: Int
    var name: String
    var typeName: String?
    /// The nested path of the owning type (`Parent.Storage`): conformances are keyed by it, not by the simple name.
    var typePath: String?
    var kind: FuncKind
    var params: [ParamInfo]
    var loc: SourceLoc
    var declared: Set<EffectName>?
    /// The reason of an `unchecked:` annotation: the body is not checked, and callers see `declared`.
    var unchecked: String?
    /// Spelling errors in annotations, reported as diagnostics.
    var annotationErrors: [(SourceLoc, String)] = []
    var calls: [CallSite] = []
    var identRefs: [(name: String, loc: SourceLoc)] = []
    var memberRefs: [(qualifier: String, name: String, loc: SourceLoc)] = []
    var propRefs: [PropRef] = []
    var locals: Set<String> = []
    var hasBody: Bool
    var pureByConfig = false
    /// The dependency package the declaration comes from; nil for the project's own code.
    var package: String?
    var isDependency: Bool { package != nil }
    /// `get`, `set`, `willSet`, `didSet` for accessor nodes.
    var accessorName: String?
    /// Static, class or global stored property: its initialiser runs on first read, not at construction.
    var runsOnRead = false
    /// Where the owning property or subscript is declared (accessor and property-initialiser nodes).
    var ownerLoc: SourceLoc?
    /// Where the index records the definition, when that differs from `loc`.
    /// Declared `static` or `class`: the only functions an implicit member expression (`.name(...)`) can name.
    var isStatic = false
    var defLoc: SourceLoc?
    /// The function whose body declares this one (local functions); nil for members and globals.
    var parent: FuncInfo?
    /// Names of the local functions declared directly in this body.
    var localFuncs: Set<String> = []
    /// Parameters declared with a function type: calling one adds nothing here, because the closure or
    /// function passed in is charged where it is written (see "Closure values" in the README).
    var closureParams: Set<String> = []
    /// Result-builder attributes on the declaration or on its parameters: bodies run `build*` of those types.
    var builders: Set<String> = []
    var paramBuilders: Set<String> = []
    /// Parameters whose type is a name that may be a function-type alias (resolved against `funcAliases`).
    var aliasParams: [String: String] = [:]
    /// Local `let` bindings of a closure literal or a function reference.
    var localClosures: Set<String> = []
    /// Types declared directly in this body: the index has no symbols for them.
    var localTypes: Set<String> = []
    /// Local `let` bindings of a reference to a function (`let f = Date.init`): the callee name, qualifier.
    var localFuncRefs: [String: (name: String, qualifier: String?)] = [:]
    /// An initialiser declared `public`, `open` or `package` in a type that is: callers outside the analysed
    /// sources may exist.
    var isOpenInit = false
    /// The internal names of the parameters, in order (a function, initialiser or closure).
    var paramNames: [String] = []
    /// Names bound by a pattern inside the body (`let op = ...`, `for op in`): a use of a parameter that one of
    /// them shadows is not a use of the parameter.
    var shadowing: Set<String> = []

    init(
        id: Int, name: String, typeName: String?, kind: FuncKind, params: [ParamInfo],
        loc: SourceLoc, hasBody: Bool
    ) {
        self.id = id
        self.name = name
        self.typeName = typeName
        self.kind = kind
        self.params = params
        self.loc = loc
        self.hasBody = hasBody
    }

    var labels: [String] { params.map(\.label) }

    var qualifiedName: String {
        let base = typeName.map { "\($0).\(name)" } ?? name
        let sig = "(" + params.map { $0.label == "_" ? "_:" : "\($0.label):" }.joined() + ")"
        switch kind {
        case .getter, .setter, .observer:
            return base + (name == "subscript" ? sig : "") + " { \(accessorName ?? "get") }"
        case .propertyInit: return base + " { init }"
        case .closureValue: return name
        case .deinitializer: return base
        default: return base + sig
        }
    }

    /// Whether a call with `labels` can bind to this declaration.
    func accepts(_ call: [String]) -> Bool {
        func go(_ ci: Int, _ pi: Int) -> Bool {
            if ci == call.count {
                return params[pi...].allSatisfy { $0.hasDefault || $0.variadic }
            }
            guard pi < params.count else { return false }
            let p = params[pi]
            let l = call[ci]
            if l == p.label || l == "*" {
                if go(ci + 1, pi + 1) { return true }
                if p.variadic, go(ci + 1, pi) { return true }
            }
            if p.hasDefault, go(ci, pi + 1) { return true }
            return false
        }
        return go(0, 0)
    }
}

struct ProgramFacts {
    var funcs: [FuncInfo] = []
    var typeNames: Set<String> = []
    var enumCases: Set<String> = []
    /// Names that a generic parameter, an associated type or a typealias declares: a metatype argument spelled
    /// with one of them (`decode(Item.self)`) may be any type, whatever a struct of that name does.
    var typeParameterNames: Set<String> = []
    /// Inherited type names per type path (`Parent.Storage`). An extension is keyed by the path as written.
    var conforms: [String: Set<String>] = [:]
    var userEffects: [EffectName: [EffectName]] = [:]
    var globalVars: Set<String> = []
    var staticVars: [String: Set<String>] = [:]
    var effectDeclLocs: [EffectName: SourceLoc] = [:]
    /// Declarations of mutable global and static stored properties (the name token).
    var mutableVarLocs: [SourceLoc] = []
    /// Protocols declared `public`, `open` or `package`: conformances outside the analysed files may exist.
    var publicProtocols: Set<String> = []
    /// Protocols declared `public`, `open` or `package` in dependency packages. With `dependencies: all` every
    /// module of the build is analysed, so their conformances are all known (closed world); otherwise they are
    /// open like the above.
    var dependencyProtocols: Set<String> = []
    /// Names of `typealias X = (...) -> ...`.
    var funcAliases: Set<String> = []
    /// Clauses of `#if` blocks. The compiler sees one branch; the index has nothing for the others.
    var conditionalRegions: [SourceRegion] = []
    /// Types declared `@propertyWrapper` and `@resultBuilder`.
    var wrapperTypes: Set<String> = []
    var builderTypes: Set<String> = []
    /// Stored properties with attributes that may name a property wrapper: owner type, property name, attributes.
    var wrappedProps: [WrappedProp] = []
    /// Stored properties declared in types, in source order.
    var storedProps: [StoredProp] = []
    /// The value of each `lhs = rhs` assignment, by the position of the name written on the left.
    var assignments: [LocKey: ValueExpr] = [:]
    /// Structs (`file#TypePath`) that declare an initialiser in their body: they have no memberwise one.
    var structsWithInit: Set<String> = []
    /// Every closure literal and its named parameters (ClosureFlow.swift).
    var closureLiterals: [ClosureLiteral] = []
}

/// A span of a source file, 1-based lines and UTF-8 columns.
struct SourceRegion {
    var file: String
    var start: (line: Int, column: Int)
    var end: (line: Int, column: Int)

    func contains(_ l: SourceLoc) -> Bool {
        guard l.file == file else { return false }
        let p = (l.line, l.column)
        return (start.line, start.column) <= p && p <= (end.line, end.column)
    }
}

struct WrappedProp {
    var owner: String?
    var name: String
    var attributes: [String]
    /// The property name token.
    var loc: SourceLoc
}

/// A closure literal: where it is written and the names of its parameters (nil for `_`).
struct ClosureLiteral {
    var region: SourceRegion
    var params: [String?]
    /// Written with no parameter list, so `$0` names the arguments.
    var anonymous: Bool
}
