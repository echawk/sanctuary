# Coverage of the Swift constructs a real-world codebase uses

This table is about one codebase and how often it uses each construct. [language.md](language.md) covers the language
itself, feature by feature, with a program to accept and one to reject for each.

The counts come from `grep` over the app, server and package sources of a real-world Swift codebase
(approximate: a count is the number of lines that mention the construct). Every row with a fixture is
run in both modes by `CoverageTests`; the fixture's declarations carry their expected effects in a
trailing `// expect:` comment (`expect[index]:` and `expect[syntactic]:` for a mode that differs).
Constructs that run code the syntax does not show are also in the mutation corpus
(`Fixtures/CoverageCorpus.swift`): an effect inserted in the body of the callback, accessor, builder or
initialiser must reach its `@Pure` drivers, in both modes (`MutationCallbackTests`, `MutationTests`).

Status: `covered` means the effects are tracked; `covered-unknown` means the construct is not modelled and is
reported as an unknown callee (`.unknown`), never as pure; `gap` means a known hole; `n/a` means a real-world codebase does not
use it (a fixture exists when the construct is cheap to model, shown in the last column).

Fixture names are `Coverage<Name>.swift` unless stated. Mutation: `corpus` is `CoverageCorpus.swift`.

| Construct | Example | Uses | Status | Fixture / mutation |
|---|---|---|---|---|
| `@propertyWrapper` definition | none | 0 | n/a (covered anyway) | Wrappers, corpus |
| property wrapper accessors and `init(wrappedValue:)` | none in source | 0 | covered | Wrappers, corpus |
| `$name` projected value | none | 0 | covered | Wrappers, corpus |
| framework wrappers (`@State`, `@Environment`, `@Bindable`, ArgumentParser `@Option`) | — | 776 | covered (listed as pure) | SwiftUI |
| unlisted wrapper (`@AppStorage`) | none seen | 0 | covered-unknown (unknown callee at each use) | Wrappers |
| `@Observable`, `@ObservationIgnored` | — | 56 | covered | Wrappers |
| `@MainActor`, `nonisolated`, actors | — | 119 | covered (isolation is not an effect; the state of an actor is `.sharedState`) | Declarations, Async (not a Coverage fixture) |
| `@TaskLocal` | none | 0 | n/a (covered anyway) | Wrappers |
| `@resultBuilder` definition and use | none | 0 | n/a (covered anyway) | Builders, corpus |
| SwiftUI `ViewBuilder` bodies | — | ~600 | covered for catalogued views and modifiers (pure); any other SwiftUI symbol is covered-unknown; no separate actions summary yet (decision 23) | SwiftUI, SwiftUICatalogTests |
| `#if`, `#elseif`, `#else`, `canImport`, `os()` | — | 55 | covered (inactive branch read syntactically) | Conditional |
| `#file`, `#line`, `#function`, `#Preview` | — | 8 | covered | Literals |
| macros without source (`#name`, `@Name`) | — | 0 | covered from the expansions that a debug build saves (decision 29); else covered-unknown (a `catalog:` entry vouches) | LanguageMacros, LanguageNext, MacroReadingTests |
| `#selector`, `perform(#selector(...))` | — | 0 | covered (decision 30); a message or key named by a value is covered-unknown | LanguageMessages, MessageTests |
| `@Test`, `#expect`, `#Predicate` | Tests only (not analysed), none | 0 | n/a | none |
| macro declarations | — | 4 | covered (the declaration has no body) | none |
| key path expression `\T.p`, `\.p` | — | 760 | covered (property reads charged where written) | KeyPaths |
| `KeyPath<>` / `WritableKeyPath<>` parameter | — | 4 | covered (read through a subscript: pure) | KeyPaths |
| key path as function (`map(\.p)`) | — | ~300 | covered | KeyPaths |
| `some` / `any` types | — | 1105 | covered | Declarations |
| generic functions, `where` clauses | — | 112 | covered | Declarations |
| `rethrows`, typed `throws(E)` | — | ~2970 | covered | Declarations |
| `Codable`: `init(from:)`, `encode(to:)` | — | 58 | covered (callback from JSONEncoder/Decoder) | CbDecode, CbEncode, corpus |
| synthesised Codable, `RawRepresentable`, `CaseIterable` members | — | 530 | covered (pure) | Declarations |
| `hash(into:)` | — | 1 | covered (callback from Set/Dictionary) | CbHashing, corpus |
| `static func ==` | — | 1 | covered | CbEquality, CbHashing, corpus |
| `static func <` | — | 16 | covered (callback from `sorted`, `min`, `<`) | CbOrdering, corpus |
| `sorted()`, `sorted(by:)`, `min`, `max`, `sort` | — | 73 | covered | CbOrdering |
| `CustomStringConvertible`, `description` | — | 38 | covered (callback from interpolation and `String(describing:)`) | CbDescription, corpus |
| string interpolation | — | 2996 | covered (the description union) | CbDescription |
| text conversions on existentials and generics (`any Error`, `String(describing:)`, `localizedDescription`) | — | 38 | covered-convention (pure by convention, `pure_text_conversions`; each conformance is checked against `@Pure`, see "Text conversions" in the README) | TextConversions |
| multiline strings, `#"..."#` strings | — | 2774 | covered (pure) | Literals |
| `Regex` literals and builders | — | 241 | covered (pure) | Literals |
| `for in` over a source `Sequence` | — | 1161 (6 over a source type) | covered (`makeIterator`, `next`) | CbSequence, corpus |
| `for await` | — | 6 | covered | AsyncSequence |
| custom `Sequence`, `IteratorProtocol` | none | 0 | n/a (covered anyway) | CbSequence, corpus |
| `async let`, task groups, `Task {}` | — | 22 | covered | Async (not a Coverage fixture) |
| `static let`, `static var` | — | 703 | covered (`static var` is `.mutableGlobal`) | Declarations |
| `defer` | — | 76 | covered | Declarations, corpus |
| `inout` parameters | — | 190 | covered | Declarations |
| operator declarations, operators as values (`reduce(0, +)`) | — | 58 | covered | Closures, Declarations |
| `subscript` | — | 1 | covered | Declarations |
| enums with payloads | — | 268 | covered | Declarations |
| property observers `willSet`, `didSet` | none | 0 | n/a (covered anyway) | Wrappers, corpus |
| `deinit` | — | 1 | covered | Declarations |
| `weak`, `unowned`, `lazy var` | — | 11 | covered (a `weak var` is `.sharedState`, `unowned(unsafe)` is `.unsafe`) | Declarations |
| closure parameters that flow on (forwarded, called by a stored closure, or a closure literal's own parameter) | — | ~60 | covered in index mode (decision 22; `.unknown` when the flow is not fully visible) | ClosureFlowTests |
| stored closure properties | — | 256 | covered-unknown in syntactic mode; index mode resolves a `let`, or a `var` that other modules cannot set, whose every value is visible, also when it is passed on, bound to a name or kept in a collection or lock (decisions 21 and 28), else unknown | Closures, StoredClosureTests |
| closure parameters, `@escaping`, `@Sendable` | — | 140 | covered (effects of the argument, Koka style) | Closures |
| closure parameter that is stored or escapes | — | few | covered when it reaches a stored closure property that resolves (an initialiser parameter), else covered-unknown | Closures, StoredClosureTests |
| function references as arguments (`g(f)`) | — | 680 | covered | Closures |
| function-type typealiases | — | 8 | covered | Closures |
| local types, local functions | — | 37 | covered (their bodies count in the enclosing declaration) | Declarations, corpus |
| `callAsFunction` | — | 2 | covered | Declarations, corpus |
| default arguments | — | 194 | covered (charged to the callee, so every call carries them) | Declarations, `defaultArgumentsAreMutated` |
| protocol extensions, conditional conformance | — | 130 | covered | Declarations |
| existentials and protocol dispatch | — | 534 | covered | Declarations, Protocols |
| `Result` and `try?` | — | 414 | covered | Declarations |
| unsafe pointers and buffers | — | 66 | covered (`.unsafe`) | Literals |
| `@dynamicMemberLookup` | none | 0 | n/a (covered anyway) | LanguageProtocols |
| `@globalActor` | none | 0 | n/a (covered anyway) | LanguageConcurrency |
| `associatedtype` | none | 0 | n/a (covered anyway) | LanguageProtocols |
| `Sequence` algorithm (`map`) over a source sequence | none | 0 | covered (the callback union) | CbSequence, LanguageProtocols |
| subscripts taking closures | none | 0 | covered (the closure is charged where it is written) | LanguageFunctions |
| `inout` closure or `@autoclosure` parameter | — | few | covered-unknown for `@autoclosure` stored, else covered | Closures |
| C function from a system header (`socket`, `read`, `kevent`) | dependency code | n/a to a real-world codebase itself | covered (libc catalog, round 6) | DepProject |
| C function of another C library (`CFixture.fixture_add`) | — | few | covered-unknown (`.unknown` naming the module and symbol; `assume:` vouches, and an unused entry is reported) | DepProject |
| C struct field, enumerator, object-like macro, imported struct `init` | dependency code | many | covered (pure data) | DepProject |
| public protocol declared in a dependency | `server` through Hummingbird, NIO | many | covered (closed world under `--dependencies all`, open otherwise) | DepProject |
| dependency code the build did not compile (other platform, inactive `#if`, a whole file of a compiled target) | swift-nio, swift-collections | ~1.9k functions in `server/` | covered by name inside its own package (a project call to it is not traced) | DepProject (`OtherPlatform`) |

## Precision rules

- An implicit member expression `.name(...)` names a static member or an enum case of the contextual type. In
  syntactic mode only `static` and `class` functions of that name are candidates; with none and no enum case of
  that name it is an unknown callee. It never takes an instance method, or a function of another module.
- `decode(T.self)` and `decodeIfPresent(T.self, ...)` reach `T.init(from:)` alone when `T` is a toolchain type
  (`String`, the integer and floating types, `Bool`, `UUID`, `Date`, `Data`, `URL`, `Decimal`) or a source type with
  its own `init(from:)`. A source type with the synthesised initialiser keeps the union (its stored properties may
  be any source type), as does a generic parameter, an associated type, a typealias, `[T].self` or a metatype value.
  The dispatch of `any Decoder` itself is the standard library's protocol: its requirements are pure by the
  `Swift.*` catalog entry, and source conformances of `Decoder` in the caller's package stay targets. The decoder
  is a value the caller supplies, so what it does is charged where it is made, as for closure parameters.
- Objective-C classes are spelled without their `NS` prefix in qualified names (`Foundation.Number`). A lookup that
  misses retries with the prefix for an Objective-C symbol, so `Foundation.NSNumber.*` applies to it.

## Imprecision that is designed in

- A callback into source is the union of every implementation of the protocol requirement, filtered by
  declared conformance. Neither mode knows the element type of `sorted()` or the type behind `"\(x)"`.
  With dependencies analysed the union is per package: a call from package P reaches the implementations in P only.
- A callback is not triggered by a call that cannot run a source implementation: `==`, `<`, `hash(into:)`
  and the algorithm names on a scalar type of the standard library or Foundation (`Swift.Int.==`, `String.<`,
  `Int.max`), `Swift.==` on two metatypes (`T.self == Int.self`), and a subscript that is not `Dictionary`'s key
  lookup (`Array.subscript`). Containers and protocols (`Array.==`, `Equatable.!=`, `Dictionary.subscript`) keep
  the union, because they compare elements of any type. What stays imprecise: a `Dictionary` or `Set` of a type
  the index does not name, and `Sequence.lazy`, `zip` and `allSatisfy` over any sequence.
- Conformances are keyed by the nested type path (`Parent.Iterator`), not the simple name, so a package's many
  `Iterator` types are different types. An extension is keyed by the path as written; a key matches a type when one
  path ends with the other (`extension Module.Parent.Iterator` against `Parent.Iterator`), which joins a top-level
  `Iterator` with a nested one: imprecise, never unsound. A typealias spelled in an extension is not resolved.
- A call that names a source type through its parent (`Outer.Inner(x)`) runs that type's initialisers, and
  `self.init(...)` runs an initialiser of the enclosing type, in syntactic reads (index mode has the symbol).
- `type(of:)` runs no code, and an imported C string constant read as a static property
  (`FileAttributeKey.modificationDate`) is data.
- A `.swift` file of a compiled target that the build skipped whole (another platform) is read by name, so a call
  from a `#if` branch into it finds the callee. Its functions join the by-name unions of their own package.
- A node of a `#if` branch the build did not compile (`twins`) is reached only from a call that resolved to a node
  of the same file; a node of the same qualified name in another file or package is another function.
- Default argument expressions are charged to the callee, so every call carries their effects even when
  the caller passes the argument.
- `callAsFunction` on a value whose type the sources do not show is every implementation by name, plus the unknown
  call, in syntactic mode.
- `#if` branches the compiler did not build are read syntactically. Identifier references in inactive
  branches are not resolved.
- SwiftUI bodies are pure for catalogued views and modifiers; the action closures count for the enclosing function (decision 23).

## Remaining gaps

1. A source `Sequence`'s generic algorithms (`map`, `filter`) reach the iterator only through the union: imprecise.
2. The open rows of [language.md](language.md).
3. A function-typed parameter assigned to a property inside a method is not recorded by the index, so that flow is `.unknown`; a closure parameter read through a dependency's lock box or enum payload (swift-log `factory`, NIO `producerContinuation`) is not followed.

## `assume:` coverage

| Construct | Where | Status | Fixture |
|---|---|---|---|
| stored closure property, global or static called as a function (`allocator.reallocate(...)`, `sysMalloc(...)`, `LoggingSystem.factory(...)`) | swift-nio, swift-log under `server/` | covered-unknown by default; `assume:` keyed by the property vouches | AssumeTests |
| Swift function of a dependency | any | `assume:` replaces inference, trust report and `via assumption` note | AssumeTests |
| requirement (project, dependency, standard library) | `Sequence.withContiguousStorageIfAvailable`, `InventorySource` | `assume:` is the bound; project conformances are checked against it | AssumeTests |
| call read by name in an inactive `#if` branch | `HTTPField.Value.legalize` (swift-http-types) | `assume:` only by the `.member` overlay | AssumeTests |
| `assume:` entry that matches nothing | any | warning from `sanctuary assumptions`, `"unused": true` in the JSON | AssumeTests |
