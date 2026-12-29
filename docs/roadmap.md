# Roadmap: closing the coverage gaps

The gaps that remain in [coverage.md](coverage.md), with the semantics each one should get and the tests that
show it is covered. Every item keeps the fail-closed rule (design decision 17): `.unknown` is the top effect and
implies every effect, and a value is resolved only when every value it can take is visible. Every item ships
with fixture tests and mutation tests in which a real effect, routed through the new path, must still be
caught.

Done since this was written: 3 (the rule), 4 (the fail-closed part), 5, 6, 7 and most of 8; see the notes under each.
Order of what is left: 2, 4 (more catalog entries), 1 (syntactic mode), 9.

## 1. Closures passed through ordinary functions (partly done: see decision 22)

**Done (index mode):** closure-literal parameters, stored closures that call a parameter, forwarding hops, recursion and
the pool shape, with `ClosureFlowTests`; parameters stored from a method, stored functions that are passed on, bound to a
name, copied or kept in a collection, a lock or an enum's payload (decision 28), with `StoredClosureTests`. **Not done:**
syntactic mode; `why` lists the value nodes it reaches but not a separate "argument" hop line.

**Today.** A closure parameter that a function calls is effect-polymorphic at that function (Koka style). A
closure that is forwarded to another function, or stored, loses that link, and the call becomes `.unknown`.
Example: a connection pool's `returnConnection` closure handed through `operation(...)`.

**Semantics.**

- Each parameter of function type `p` is an effect variable `ε_p`.
- A function's summary is `E_own ∪ ⋃ ε_p`, taken over every `p` that the function calls, or passes to a callee
  whose summary contains that callee's own variable for the parameter.
- At a call site each `ε_p` is replaced by the effects of the argument: a closure literal (its body), a
  function reference (its summary), or a variable `ε_q` of the caller, which then flows on to the caller's
  callers. Substitution is transitive.
- A parameter that is stored (assigned to a property, captured by an escaping closure that is itself stored, or
  put in a collection) flows into that storage. A stored closure property is then resolved by decision 21: only
  when every write is visible. Otherwise `.unknown`.
- Recursion and mutual recursion: solve the summaries as a fixpoint over the call graph, starting from the
  empty set and only growing.

**Sound when.** The parameter's whole flow is visible. `ε_p` becomes `.unknown` when the parameter is:

- passed to an unanalysed function;
- called through an existential;
- converted with `withoutActuallyEscaping` around an unknown body;
- cast to `Any`.

**Coverage.**

- Fixtures:
  - pass-through with 1, 2 and 3 forwarding hops;
  - store then call;
  - a call inside `defer`;
  - a call inside `Task {}`;
  - a call inside a nested closure;
  - the connection-pool shape;
  - recursion.
- Mutations:
  - an effectful closure through each shape must be caught at the outer call;
  - a forward to an unanalysed function must stay `.unknown`.
- `sanctuary why` shows each hop: argument, then forwarding call, then the call of the parameter.

## 2. SwiftUI `ViewBuilder` bodies (partly done: see decision 23)

**Done:** the catalog, with the SDK recorded, from the views and modifiers an app uses; uncatalogued symbols stay unknown; mutations in `body` and in action closures are caught. **Not done:** a separate actions summary (action effects are charged to the enclosing function), and a `.mutableState` effect.

**Today.** SwiftUI is an unanalysed framework, so every view construction is an unknown callee.

**Semantics.** Do not assume SwiftUI is pure as a whole. Ship a catalog of SwiftUI entries, versioned against
the SDK, the same way the libc catalog is shipped:

- Constructing a `View` (built-in views such as `Text` and `VStack`, and modifiers): pure.
- Evaluating `body`: pure, apart from what the project's own code calls inside it.
- Action closures (`Button(action:)`, `.onAppear`, `.onDisappear`, `.task`, `.onChange`, `.onSubmit`, gesture
  handlers):
  - these are effect-polymorphic, using the variables of item 1;
  - their effects are charged to the enclosing view's actions summary, not to `body`;
  - so `body` stays pure while the view still reports what its handlers do.
- Writes to `@State`, `@Binding` and `@Observable` models: `.mutableState`, local to the view, never a global
  effect.

**Sound when.** A SwiftUI symbol missing from the catalog stays `.unknown`. The catalog records the SDK version
it was checked against.

**Coverage.**

- A corpus of every view and modifier used by a real-world app, so a missing catalog entry shows up as an
  unknown.
- Mutations:
  - a network call inside `body` must be a violation of a pure `body`;
  - a network call inside a button action must appear in the actions summary.

## 3. Unannotated public protocol requirements

**Done:** the rule, also for property, subscript and initialiser requirements and for `open` members.

**Semantics.** Unchanged (decision 16). A requirement with no annotation is `.unknown`, because a conformance
outside the analysed code can do anything. The fix belongs to the project: annotate the requirement with
`@Effects(...)`. Each visible conformance is then checked against that annotation, and a conformance with
more effects is a violation.

**Tooling.** `sanctuary annotate` suggests, for each unannotated requirement, the union of the effects of its
visible conformances, for a person to confirm.

**Coverage.** A mutation where one conformance exceeds the annotation must be flagged.

## 4. Property wrappers outside the project

**Done:** a wrapper with no catalog entry is `.unknown` at each use. **Not done:** the entries for the storage wrappers.

**Semantics.** Reading or writing `wrappedValue` is a call.

- A wrapper defined in analysed source is analysed like any other code.
- A framework wrapper gets a catalog entry:
  - `@AppStorage` and `@SceneStorage` read and write `env` (user defaults);
  - `@Query` and `@FetchRequest` are `db`;
  - `@Environment` and `@State` are pure reads.
- A wrapper with no catalog entry stays `.unknown` at each use.

**Coverage.** One fixture per catalog wrapper that reads and writes it. A mutation that adds a wrapper with no
catalog entry must stay `.unknown`.

## 5. `@dynamicMemberLookup`

**Done**, both forms (`dynamicMemberBad`, `dynamicKeyPathBad` in the language fixtures).

**Semantics.** `x.member` resolves to `subscript(dynamicMember:)`, both the key-path and the string form. Its
effects are that subscript's.

**Coverage.** Fixtures for both forms; a mutation with an effectful subscript.

## 6. Subscripts that take closures

**Done:** the closure is charged where it is written, and a call of the parameter adds nothing (`subscriptClosureBad`).

**Semantics.** The same as functions that take closures (item 1): a subscript is a function with brackets, and
its closure parameters are effect variables.

**Coverage.** The item 1 fixtures, written with subscript syntax.

## 7. `Sequence` algorithms over a project sequence

**Done as a union:** a source `next()` reaches every algorithm and conversion that reads a source sequence
(`sequenceMapBad`, `sequenceArrayBad`, `sequencePlusBad`). **Not done:** the concrete iterator only, where the type is
known.

**Today.** `map` over a project `Sequence` is covered only by the union of every callback.

**Semantics.**

- `map`, `filter`, `reduce`, `contains(where:)`, `first(where:)` and `forEach` cost:
  - the concrete type's `makeIterator` and `next`;
  - plus the closure's `ε`.
- The standard library algorithms go in the catalog, effect-polymorphic in both the iterator and the closure.

**Coverage.** A custom `Sequence` with an effectful `next`: the effect must appear at the `map` call and at no
unrelated call.

## 8. Constructs not yet in the matrix

**Done:** noncopyable types, parameter packs, distributed actors, key paths to methods and `yielding` accessors, and the
code of the project's own macros, from the expansions that a debug build saves (decision 29); see
[language.md](language.md). **Not done:** macros in a default argument or in the initial value of a stored property,
whose code the compiler does not save.

**Semantics.**

- Noncopyable types (`~Copyable`, `consume`, `borrowing`, `consuming`): ownership is not an effect; parse them
  and read through.
- Parameter packs: like generics, once per element.
- Code generated by the project's own macros: analyse the expansion, which the index records, and do not
  trust the declaration.
- Distributed actor calls: always `net`.

**Coverage.** Add a row and a fixture for each to [coverage.md](coverage.md), so that each is either covered or
a listed gap.

## 9. Test targets

**Semantics.** Analyse test targets in report-only mode: same rules, no gate. A test that reaches the network or
the file system by accident is a real class of bug.

**Coverage.** A test-target fixture with a hidden network call, which must appear in the report.
