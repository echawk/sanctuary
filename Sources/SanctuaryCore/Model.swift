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
    /// The value called, when the callee is an expression without a name (`(a ?? b)()`, `lock.withLock { $0 }?()`).
    var callee: ValueExpr?
    /// `x.first?()` and `x.first!()` call the value that `x.first` holds, whatever a method of that name does.
    var callsValue = false
    var isReference: Bool { labels == nil }
}

struct ParamInfo {
    var label: String
    var hasDefault: Bool
    var variadic: Bool
    /// The type as written, with its ownership words (`inout Set<Int>`).
    var type = ""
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
        /// One of `parts`: `a ?? b`, `c ? a : b`, an array or dictionary literal.
        case either
        /// What the container `parts[0]` holds: `a[0]`, `a.first`, `lock.withLock { $0 }`.
        case element
        case other
    }
    var kind: Kind
    var region: SourceRegion
    /// The name token, which is where the index records the symbol.
    var nameLoc: SourceLoc?
    /// What the syntax shows about its type.
    var shape = ValueShape.unknown
    var parts: [ValueExpr] = []
    /// The function the expression is written in, by its place in `ProgramFacts.funcs`: a bare name that the index
    /// says nothing about is a parameter or local of it.
    var scope: Int?

    static var unseen: ValueExpr { ValueExpr(kind: .other, region: .none) }

    init(
        kind: Kind, region: SourceRegion, nameLoc: SourceLoc? = nil, shape: ValueShape = .unknown,
        parts: [ValueExpr] = [], scope: Int? = nil
    ) {
        self.kind = kind
        self.region = region
        self.nameLoc = nameLoc
        self.shape = shape
        self.parts = parts
        self.scope = scope
    }

    init(either parts: [ValueExpr]) {
        self.init(kind: .either, region: parts.first?.region ?? .none, parts: parts)
    }

    init(elementOf container: ValueExpr) {
        self.init(kind: .element, region: container.region, parts: [container])
    }
}

/// How a local constant gets the function it holds (FunctionValues.swift).
struct ValueBinding {
    enum Origin {
        case value(ValueExpr)
        /// `if let f`: the optional of the same name outside.
        case unwrapped(ValueExpr)
        /// `case .run(let f)`: the payload `index` of `count` of the case named at `caseLoc`.
        case payload(caseLoc: SourceLoc, name: String, index: Int, count: Int)
        /// Anything else: a `var`, a closure's parameter, a tuple element.
        case unseen
    }
    var origin: Origin
    var loc: SourceLoc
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
    /// Every write is in the analysed sources: the setter is not `public`, `open` or `package`.
    var writesVisible: Bool
    /// The type as written; nil when the initial value gives it.
    var typeText: String?
    /// Set once: a `let`, unless it is a lock or another object whose contents change.
    var isConstant: Bool {
        isLet && (typeText.map { !$0.contains("<") } ?? (initializer?.kind == .closure))
    }
    /// A `var` of optional type without an initial value holds `nil`.
    var startsAsNil: Bool { initializer == nil && ["?", "!"].contains(typeText?.last) }
    var initializer: ValueExpr?
}

enum FuncKind {
    case function, initializer, requirement
    /// Accessors, stored-property initialisers and `deinit` are call-graph nodes too.
    case getter, setter, observer, propertyInit, deinitializer
    /// A closure or function value that a stored property may hold (StoredClosures.swift): no body of its own,
    /// it takes the effects of the sites written inside it.
    case closureValue
    /// A property or subscript a protocol requires.
    case propertyRequirement

    /// Nodes of a property or subscript, found by its name rather than as a callee.
    var isAccessor: Bool {
        [.getter, .setter, .observer, .propertyInit, .propertyRequirement].contains(self)
    }
    var isRequirement: Bool { self == .requirement || self == .propertyRequirement }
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
    /// The local constants and closure captures, by name: what each may hold when it is a function.
    var valueBindings: [String: [ValueBinding]] = [:]
    /// An initialiser declared `public`, `open` or `package` in a type that is: callers outside the analysed
    /// sources may exist.
    var isOpenInit = false
    /// The internal names of the parameters, in order (a function, initialiser or closure).
    var paramNames: [String] = []
    /// Names bound by a pattern inside the body (`let op = ...`, `for op in`): a use of a parameter that one of
    /// them shadows is not a use of the parameter.
    var shadowing: Set<String> = []
    /// The declaration in the source, from its first token to its last.
    var region: SourceRegion?
    /// The result type as written; nil for a function that returns nothing.
    var result: String?
    /// The attributes on the declaration and its function-typed parameters, for `Attributes.swift`.
    var attributes: [(name: String, loc: SourceLoc)] = []
    /// Constructs in the body the analysis does not model (LanguageSupport.swift).
    var unmodelled: [(what: String, loc: SourceLoc)] = []
    /// `#name(...)` for macros the analysis does not know, by the place of the name.
    var macros: [(name: String, loc: SourceLoc)] = []
    /// The type of each cast that is checked while the program runs.
    var casts: [(type: String, loc: SourceLoc)] = []
    /// What the syntax shows about the type of each parameter and local.
    var bindings: [String: [ValueShape]] = [:]
    /// Names that cannot be assigned to: a write through one of them goes through a reference.
    var constants: Set<String> = []
    /// Local `var`s, with the number of closures around the declaration.
    var localVars: [String: Int] = [:]
    /// Uses of a local `var` inside a closure that may outlive the call (SharedState.swift).
    var capturedVars: [CapturedVar] = []
    /// Uses of a local function or closure, listed in `capturingLocals`, as a value.
    var localValueUses: [CapturedVar] = []
    /// Writes through a name that cannot be assigned to, so through a reference.
    var referenceWrites: [(text: String, loc: SourceLoc, target: ValueShape, depth: Int)] = []
    /// Locals bound to an object made in this body.
    var madeHere: Set<String> = []
    /// The local each constructor call in an initial value makes, by the position of the call.
    var madeAt: [LocKey: String] = [:]
    /// Expressions read in order by an operator or string interpolation.
    var orderedUses: [(shape: ValueShape, loc: SourceLoc)] = []
    /// `for` loops, whose iterator the syntax does not show.
    var loops: [Loop] = []
    /// Property wrappers on locals and parameters.
    var localWrappers: [WrappedProp] = []
    /// Local functions and closures that use a `var` of the enclosing body.
    var capturingLocals: Set<String> = []
    /// `mutating`, or an accessor that is: a write to `self` stays in the caller's variable.
    var isMutating = false
    /// A `distributed` method: the actor may live on another machine.
    var isDistributed = false
    /// An `open` member of an `open` class: other modules may override it.
    var isOpenMember = false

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
        case .propertyRequirement: return base + (name == "subscript" ? sig : "")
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
    /// Structs (`file#TypePath`) that declare an initialiser in their body: they have no memberwise one.
    var structsWithInit: Set<String> = []
    /// What each `typealias` stands for, and the written or initial type of each property by its owner's simple name.
    var typeAliases: [String: String] = [:]
    var propertyShapes: [String: [String: ValueShape]] = [:]
    /// Stored properties whose every access has an effect: a `var` of a class or actor, a task-local value.
    var stateVars: [StateVar] = []
    /// The receiver of each member access, by the position of the member's name.
    var receivers: [LocKey: Receiver] = [:]
    /// Calls (by the position of the callee's name) that read a set or dictionary in order and pass the result where
    /// order is lost, and those whose closure keeps state between elements (OrderFreedom.swift).
    var orderFreeUses: Set<LocKey> = []
    var statefulCalls: Set<LocKey> = []
    /// `values.reduce(0, +)`: what is summed, by the position of `reduce`.
    var sums: [LocKey: ValueShape] = [:]
    /// Key-path components that may be written through.
    var keyPathWrites: Set<LocKey> = []
    /// Classes and actors, and types declared `@dynamicMemberLookup`.
    var referenceTypes: Set<String> = []
    var protocolNames: Set<String> = []
    /// The types of the values that an enum's cases carry.
    var payloads: [String: [String]] = [:]
    /// Types with an attribute the analysis does not know: a macro may add members and accessors to them.
    var macroTypes: Set<String> = []
    /// The unknown attributes on each type, by the place of the name; the roles of each macro the sources declare; and
    /// the attributes whose macros have been read (MacroReading.swift).
    var typeMacros: [String: [LocKey]] = [:]
    var macroRoles: [String: Set<String>] = [:]
    var readMacros: Set<LocKey> = []
    /// Types declared `@globalActor`: their name as an attribute isolates, it wraps nothing.
    var globalActors: Set<String> = []
    /// Names of properties, tuple elements and associated values: reading a stored one runs nothing.
    var memberNames: Set<String> = []
    var dynamicMemberTypes: Set<String> = []
    /// What each mention of a property does with the functions in it, by the position of the name (StorageUse.swift).
    var storageUses: [LocKey: StorageUse] = [:]
    /// The payload types of each enum case, by the position of its name, and whether other modules can make one.
    var caseDecls: [LocKey: EnumCaseDecl] = [:]
    /// The type each `Name(...)` call makes, by the position of the name.
    var madeNames: [LocKey: String] = [:]
    /// `perform(#selector(...))`, by the place of `perform`, and the names inside each `#selector`.
    var messages: [LocKey: SelectorMessage] = [:]
    var selectorNames: Set<LocKey> = []
    /// The names of enum cases in patterns, which make no value.
    var casePatterns: Set<LocKey> = []
    /// The container whose elements (or protected value) a closure literal is given, by the closure's position.
    var lentContainers: [LocKey: ValueExpr] = [:]
    /// Every closure literal and its named parameters (ClosureFlow.swift).
    var closureLiterals: [ClosureLiteral] = []
}

struct EnumCaseDecl {
    var name: String
    var payload: [String]
    var isOpen: Bool
}

/// A span of a source file, 1-based lines and UTF-8 columns.
struct SourceRegion {
    var file: String
    var start: (line: Int, column: Int)
    var end: (line: Int, column: Int)

    static let none = SourceRegion(file: "", start: (0, 0), end: (0, 0))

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
    /// Where the attributes' names are.
    var attributeLocs: [SourceLoc] = []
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

/// A stored property that carries an effect wherever it is read or written.
struct StateVar {
    var owner: String
    var name: String
    var loc: SourceLoc
    var effect: EffectName
}

/// The value a member is reached through; `shape` is nil for the implicit `self`.
struct Receiver {
    var shape: ValueShape?
    /// Closures around the access inside its function.
    var depth: Int
}

/// `for x in sequence`: the loop calls `makeIterator()` and `next()`, which the source does not spell.
struct Loop {
    var loc: SourceLoc
    var sequence: ValueShape
    /// Where the index records the sequence's own name, if it has one.
    var nameLoc: SourceLoc?
    var isAsync: Bool
    /// The body does the same whatever the order of the elements.
    var orderFree = false
    /// What the body adds to: the order shows in the rounding unless these are integers.
    var sums: [ValueShape] = []
}

/// A local `var` used in a closure. Whether the closure outlives the call depends on where it goes.
struct CapturedVar {
    enum Destination {
        case stored
        /// Passed to a call: it escapes when the parameter does.
        case argument(callee: String, label: String?, index: Int)
        /// Bound to a local constant, which may in turn be used as a value.
        case local(String)
    }
    var name: String
    var loc: SourceLoc
    var destination: Destination
}
