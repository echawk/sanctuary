# sanctuary

An effects checker for Swift. Mark a function `@Pure` or `@Effects(.db, .clock)`;
`sanctuary check` verifies that nothing the function can reach, transitively,
performs an effect outside the declared set.

```swift
import Sanctuary

@Pure
func convert(_ q: Quantity) -> Quantity { ... }

@Effects(.db, .clock)
func consume(lot: LotID) async throws -> Lot { ... }

extension Effect {
    static let weather = Effect("weather", implies: [.net])   // user-defined effect
}
```

The attributes are peer macros that expand to nothing, so release builds are
unchanged and swiftc checks that the spelling resolves. (Peer macros cannot attach to
accessors: put the attribute on the property, or on a `get`/`set` only for the checker.)

## Installation

Add the package to `Package.swift` and depend on the `Sanctuary` library from each target you annotate:

```swift
.package(url: "https://github.com/echawk/sanctuary.git", branch: "main"),
// ...
.target(name: "App", dependencies: [.product(name: "Sanctuary", package: "sanctuary")]),
```

Build the checker with `swift build -c release --product sanctuary` (macOS or Linux; index mode needs the toolchain's
`libIndexStore`, see `docs/index-store.md`; on Linux SwiftPM needs `-Xcxx -fblocks` for the index library). What the
checker does with each feature of the language is in [`docs/language.md`](docs/language.md), the design decisions behind
the rules are in `docs/design.md`, and the plans for what is still open are in `docs/roadmap.md`.

## Usage

```sh
sanctuary check [--config .sanctuary.yml] [--json report.json] [--report]
                [--baseline file [--update-baseline]]
                [--index-store dir | --build package [--target name]] [--scratch dir]
                [--dependencies all|none|name,name] [--build-root dir] [--timings]
                [--macro-expansions dir|none]
                [-Werror group] [-Wwarning group] [-warnings-as-errors] [-suppress-warnings]
                [-strict-effects=minimal|targeted|complete] <paths...>
sanctuary assumptions [--config f] [index options] [--all] <paths...>
sanctuary annotate [check options] [--only glob]... [--write] <paths...>
sanctuary why <function> [--effect name] [--show-contained] [index and config options] <paths...>
sanctuary why --summary --effect name [index and config options] <paths...>
sanctuary print-diagnostic-groups
sanctuary dump-index <store> <files...>
```

| Option | Meaning |
|---|---|
| `--config file` | project config; default `./.sanctuary.yml` when present |
| `--report` | also list the inferred effects of every function |
| `--json file` | declared and inferred effects and violations per function, plus the trust report |
| `--index-store dir` | resolve calls with the type facts in a Swift index store (see below) |
| `--build package` | run `swift build` on the package, then use the index store it wrote; `<paths>` defaults to `<package>/Sources` |
| `--target name` | with `--build`: build only that target |
| `--scratch dir` | writable directory for temporary files; default `<store>/../sanctuary-scratch` |
| `--dependencies sel` | with an index: infer effects from the sources of the dependency packages: `all`, `none` (default) or package names separated by commas; the config key is `dependencies:` (see "Dependencies") |
| `--build-root dir` | the SwiftPM scratch folder that holds `workspace-state.json` and `checkouts/`; default: the nearest folder above the index store that has one |
| `--macro-expansions dir` | the code that macros wrote, as a debug build saves it; default with an index: `swift-generated-sources` in the temporary folder. `none` reads none (see "Macros") |
| `--timings` | print the time of the index load and of the analysis to stderr |
| `--baseline file` | fail only on violations the file does not list |
| `--update-baseline` | rewrite the baseline from the current violations and exit 0 |
| `-Werror group` | turn the warnings of a diagnostic group into errors (repeatable) |
| `-Wwarning group` | keep a group's warnings as warnings (repeatable; not for groups that are errors by default) |
| `-warnings-as-errors` | turn every warning into an error |
| `-suppress-warnings` | hide the remaining warnings (not combinable with `-Werror` or `-warnings-as-errors`) |
| `-strict-effects=level` | `minimal`, `targeted` (default) or `complete`; the config key `strict_effects` is overridden by it (see "Unknown effects") |
| `assumptions [--all]` | list every assumption the run rests on: `unchecked` functions, `assume` and `catalog` entries; `--all` adds the built-in catalog |
| `why <function>` | where each inferred effect of a function comes from (see "Why does it have this effect?"); `<function>` is a qualified name, with or without its labels, or `file:line`; the other options are those of `annotate` |
| `--effect name` | with `why`: explain one effect only; says so when the function does not have it |
| `--show-contained` | with `why`: print the chain below every contained `unsafe` edge (see "Effects") |
| `--summary` | with `why --effect name`: count the project functions per origin of that effect |

Exit codes: 0 clean or warnings only, 1 at least one error, 2 usage error, parse error, or a missing or
unreadable index (missing `libIndexStore`, failed build). A path that holds no Swift file is an error too. Without `--index-store` or `--build` the run
is purely syntactic and needs no build.

## Diagnostics

Diagnostics use compiler style, `path:line:col: <severity>: <message> [#<Group>]`, followed by notes
(`path:line:col: note: ...`) that give the effect path and suggested fixes. Each diagnostic belongs to a
group, which is what the severity flags and the baseline refer to.

| Group | Default severity | Meaning |
|---|---|---|
| `UndeclaredEffect` | error | a call performs an effect that the caller's annotation does not allow |
| `UnknownCallee` | error | a call to a function the checker cannot resolve is assumed to perform `.unknown` (a warning under `minimal`) |
| `UnknownEffect` | error | an annotated function reaches `.unknown` from a protocol dispatch, a closure of unknown origin or an unmodelled construct (a warning under `minimal`) |
| `InvalidEffectName` | error | an annotation names an effect that is not declared |
| `InvalidAnnotation` | error | an `@Pure` or `@Effects` annotation is malformed, or an `unchecked:` reason is empty |
| `MissingEffectAnnotation` | warning | a declaration under `require_annotations` has no effect annotation; the note gives the fix |
| `UnannotatedProtocolRequirement` | warning | a call goes through a public protocol requirement that has no annotation |
| `ParseError` | error | the source does not parse |

`sanctuary print-diagnostic-groups` lists the groups with their default severity. Errors that are errors
by default cannot be downgraded: `-Wwarning` on such a group is a usage error.

Severity flags follow swiftc. The config keys `werror: [Group]` and `wwarning: [Group]` apply first, then
the command-line flags in order; for each group the last one that names it wins, and `-warnings-as-errors`
resets every group to error from that point on. `-suppress-warnings` drops the warnings that remain.
`-suppress-warnings` with `-warnings-as-errors` or any `-Werror` is a usage error (exit 2).

Config keys added for diagnostics:

```yaml
require_annotations: ["Sources/Domain/**", "Sources/Server/**"]   # every declaration there needs @Pure or @Effects
werror: [UnannotatedProtocolRequirement]                          # warnings of these groups fail the run
wwarning: [MissingEffectAnnotation]                               # keep these as warnings
```

### Unknown effects (fail closed)

`.unknown` is the top effect: it implies every effect. Lack of information is `.unknown`, never `.io`:
an unknown callee, an unannotated public protocol requirement or `open` member, a closure of unknown origin, a macro
whose code was not read, a result builder without source, and any syntax the checker does not know (decision 24). Only
`@Effects(.unknown)` accepts it. `.io` means known I/O only (`readLine`, `Process`).

`-strict-effects=<level>` (or `strict_effects:` in the config; the flag wins) chooses how strict that is:

| Level | UnknownCallee and UnknownEffect | `require_annotations` | MissingEffectAnnotation |
|---|---|---|---|
| `minimal` | warnings | as configured | warning |
| `targeted` (default) | errors in annotated functions | as configured | warning |
| `complete` | errors in annotated functions | applies to every analysed file | error |

Migrate with `targeted` and `--baseline`; `complete` is the goal. The level only sets the default severities:
`werror`, `wwarning` and the other flags apply afterwards, so `-strict-effects=minimal -Werror UnknownCallee`
re-raises those warnings.

### Guarantee

For every function annotated `@Pure` or `@Effects`, every effect reachable through analysed source is declared. The only assumptions are those in the trust report: catalog entries, `unchecked` annotations, `assume` entries and documented model limits.

- **catalog entries** (`catalog:`, and the built-in catalog): a named API is trusted to perform the listed effects.
- **`unchecked` annotations**: `@Pure(unchecked: "reason")` or `@Effects(.db, unchecked: "reason")`. The body is not
  checked; callers see exactly the declared set. The reason is required and must not be empty.
- **`assume` entries**: `assume:` in `.sanctuary.yml`, for a symbol the user vouches for, including C and FFI
  symbols. `symbol` is a qualified name (`CGMP.__gmpz_add`), a USR, or a qualified name ending in `*`
  (`CGMP.__gmpz_*`). `effects` and `reason` are required. They apply like catalog entries, with the same precedence.
- **convention: text conversions are pure**: the requirements below are treated as annotated `@Pure` (see "Text conversions"). `pure_text_conversions: false` turns it off.
- **documented model limits**: the "Known limits" below.

```yaml
assume:
  - symbol: CGMP.__gmpz_*
    effects: []
    reason: GMP arithmetic on values only
```

`sanctuary assumptions` prints every assumption of a run (`--all` adds the built-in catalog). The JSON trust report
has the same list as `assumptions`. A violation whose effect path passes through an unchecked function or an
assumption gets a note, `via assumption '<name>' (reason: <reason>)`.

#### What to write in `symbol:`

A key is the symbol's qualified name as `sanctuary` prints it in an effect path or in the unknown-callee list. Leading
components and the argument list are optional: `NIOCore.ByteBufferAllocator.init()`, `ByteBufferAllocator.init()` and
`ByteBufferAllocator.init` are one entry. A trailing `*` covers every symbol with that prefix. Which spelling applies
depends on what the symbol is:

| The symbol is | Write | Meaning |
|---|---|---|
| a C or Objective-C function, or an index-resolved call of a symbol without source (`Darwin.SIG_IGN`) | `CGMP.__gmpz_add`, a USR, `CGMP.__gmpz_*` | the call performs the listed effects |
| a Swift function or initialiser of a dependency package (needs `--dependencies`) | `Module.Type.member(label:)` or `Module.function(label:)`, shortened as above | replaces inference: callers see exactly the listed effects, as if the function were annotated; its body is not judged. The entry is in the trust report and a violation through it gets the `via assumption` note |
| a stored closure called as a function: a property (`allocator.reallocate(...)`), a global (`sysMalloc(...)`) or a static (`LoggingSystem.factory(...)`) | the property, never the call: `ByteBufferAllocator.reallocate`, `NIOCore.sysMalloc`, `Logging.LoggingSystem.factory` | calling it performs the listed effects. Without an entry a stored closure is an unknown callee, unless every value it can hold is visible (see "Stored closure properties") |
| a protocol requirement, of the project, of a dependency or of the standard library | `Module.Protocol.requirement(label:)`, e.g. `FixtureDep.Record.loadRecord()`, `Sequence.withContiguousStorageIfAvailable` | the bound, as if the requirement were annotated: a call through it has exactly the listed effects, and the project's conformances are checked against it (a conformance with more effects is a violation, `required by assumed '<key>'`) |
| a call the build did not compile (in a `#if` branch the active configuration skips) or a file outside the index | `.member`, e.g. `.withContiguousStorageIfAvailable` | such a call is read by name; the receiver's type is unknown, so only the member overlay (any receiver) can match. A qualified key does not |

Two limits keep the entries honest. A function of the project itself is never replaced by an entry: it has its own
annotation, `unchecked:` and `default_pure`. A key never matches through the built-in catalog or the pure-owner rule:
what the catalog already knows needs no entry.

`sanctuary assumptions` lists the entries of a run. An `assume:` entry that no lookup of the run used is reported as a
warning, so a mistyped key shows up instead of silently doing nothing:

```text
warning: assume entry 'ByteBufferAllocator.realloc' matched nothing in the analysed code (check the spelling ...) [#UnusedAssumption]
sanctuary: 41 assumptions, 1 unused
```

Run it with the same paths and `--dependencies` as `check`: an entry for a dependency function matches nothing if the
dependency is not analysed. The JSON trust report marks the same entries with `"unused": true`. Exit code stays 0.

`require_annotations` checks functions, initialisers, deinitialisers, subscripts and the accessors of computed
properties and observers. Stored-property initialisers, local functions and closures are not checked. A
declaration is covered when it has its own annotation, an inherited one (from its property or protocol
requirement) or the `default_pure` config.

Example output:

```text
Sources/App/A.swift:7:26: error: call to 'middle()' performs effect '.clock', but 'outer()' is declared @Pure [#UndeclaredEffect]
Sources/App/A.swift:7:26: note: effect path: outer() -> middle() -> inner() -> Date()
Sources/Domain/B.swift:3:6: warning: 'quantity()' has no effect annotation [#MissingEffectAnnotation]
Sources/Domain/B.swift:3:6: note: inferred effects: none
Sources/Domain/B.swift:3:6: note: insert '@Pure'
```

Adopting on a legacy module: `--baseline sanctuary-baseline.json --update-baseline` records the
current violations; later runs with `--baseline sanctuary-baseline.json` fail only on new ones.
Entries are keyed by function signature and effect (no line numbers), with a count; a second
violation of the same effect in a baselined function does not fail, a new effect does. Stale
entries are reported ("fixed") and never fail. A missing baseline file is exit 2.

## Annotating an existing codebase

`sanctuary annotate` writes the inferred annotation on every declaration that `require_annotations` checks and
that has none yet. It runs the same analysis as `check` (`--config`, `--index-store`, `--build`, `--dependencies`,
`--scratch` and the rest work the same way). It prints a dry run; `--write` edits the files. `--only <glob>` restricts
which files are edited (same glob syntax as `require_annotations`, repeatable); the analysis still covers every path.

Only declarations that `require_annotations` checks are annotated, so the paths must be covered by that key. A
declaration is skipped when it already has `@Pure` or `@Effects`, when an inherited annotation or `default_pure`
covers it, when it is a protocol requirement, or when it is a local function or a closure. A property is annotated
once, on its `var`, never on each accessor.

What is inserted: `@Pure` when the inferred set is empty; otherwise `@Effects(...)` with every effect that another
member covers dropped and the rest sorted by name (`{fs, io}` becomes `@Effects(.io)`: `io` covers `fs`, so `.fs` alone would not permit the `io` half). The annotation goes on its
own line directly above the first modifier or keyword: below the doc comment, below the existing attributes
(`@discardableResult`, `@MainActor`, `@available`), at the declaration's indentation. `import Sanctuary` is added after
the last import when the file lacks it. Edits go through SwiftSyntax, so the rest of the file is byte-for-byte unchanged.

Only files whose module can see the macros are edited. The rule: a module can see them when at least one of its files
(edited or not) contains `import Sanctuary`. A module is the directory under the last `Sources` component of the path
(SwiftPM's layout); a file outside that layout is a module of its own directory. A module with no such import may not
depend on the library at all (for example C-interop, spike or test-support targets), and an inserted `@Pure` would break
its build, so its files are skipped, not edited. The check reads imports only, so a module that has just gained the
dependency needs one `import Sanctuary` by hand before annotate treats it as covered. Skipped files are listed, once
each, with the reason, and their declarations are not counted anywhere else.

Output, in this order: one line per planned insertion, one line per unknown declaration, one line per skipped file,
then the summary:


```text
Sources/App/A.swift:7: outer() -> @Pure
Sources/App/B.swift:12: Store.total -> @Effects(.clock)
unknown: Sources/App/C.swift:3 mystery() (first unknown callee: mystery(_:))
skipped: Sources/Native/D.swift (module 'Native' has no file importing Sanctuary; add the dependency and one import first)
annotate: 2 declarations (1 @Pure, 1 @Effects), 1 left unannotated (unknown), 2 files, 1 files skipped (module cannot see Sanctuary)
```

Exit 0 unless the usage is wrong or a file cannot be read or written. A file that does not parse stops the run before
anything is written.

Unknown policy: a declaration whose inferred set contains `.unknown` is never annotated automatically, because the
tool cannot say what it does. It is listed instead. Fix the callee (a catalog entry, an `assume:` entry, or an
annotation on the callee), or write `@Effects(.unknown)` on the declaration by hand; only that accepts `.unknown`.

Migration recipe, for a module that has no annotations yet:

1. Add the paths to `require_annotations` in `.sanctuary.yml`.
2. `sanctuary annotate --config .sanctuary.yml [index options] <paths>`: read the dry run.
3. `sanctuary annotate --config .sanctuary.yml [index options] --write <paths>`.
4. Review the diff. Every inserted annotation should match what the function does; a surprise is a finding.
5. `sanctuary check --config .sanctuary.yml [index options] <paths>`: no `UndeclaredEffect` and no
   `MissingEffectAnnotation` remain, except for the unknown list. Running `annotate --write` again changes nothing.
6. Commit. From then on a new effect in an annotated function is a `check` error, and the annotation is the diff that shows it.

## Why does it have this effect?

`sanctuary why <function>` prints, for each effect the function has, the shortest call chain to its origin, one hop
per line with `file:line`. The chain ends at a catalog entry, an `assume:` entry (with its reason), an annotation
(`@Pure` or `@Effects`, with `unchecked:` marked), or the first `.unknown` callee. A hop that a framework callback
produced is marked. When an annotated callee also infers the effect from its body, the chain goes on into the body
after the annotation line, because an annotation written by `sanctuary annotate` hides the real cause.

```text
$ sanctuary why pureViaMiddle --effect clock --index-store dir Sources
pureViaMiddle() (Sources/App/App.swift:7) has .clock
  Sources/App/App.swift:7: pureViaMiddle() calls viaMiddle()
  Sources/FixtureDep/Dep.swift:14: viaMiddle() calls readsClock()
  Sources/FixtureDep/Dep.swift:10: readsClock() -> catalog entry 'Date()' gives .clock
```

`<function>` is a qualified name (with or without labels), a property name, or `file:line` (the path may be a
suffix). A function without the effect says so. `why --summary --effect unsafe` counts the project functions per
origin, which shows the one API that poisons a codebase, and how many annotations declare an effect that the body
no longer infers (stale after `contain_unsafe` is switched on).

## Two modes

| | Syntactic (default) | Index store (`--index-store`, `--build`) |
|---|---|---|
| Needs | sources only | a debug build of the package, and the toolchain's `libIndexStore` |
| Callee resolution | base name and argument labels; every candidate is a possible callee | the callee's USR, from the compiler |
| Overloads, methods on inferred types | merged by name | told apart |
| Framework callees | bare member-name catalog entries | qualified names (`Foundation.FileManager.currentDirectoryPath`) |
| Dispatch | by name | overrides and conformances from the index |
| Calls the syntax does not show | the union of the source declarations they may reach | seen (string interpolation, `for in`, literals, implicit accessors) |
| When it is wrong | it reports too much: another declaration of the same name, or `.unknown` | rarely |

Index mode is the one to trust. The syntactic mode is the fallback: it is used for any file that
the index store does not contain (a file outside the built target, or a package that has not been
built), and when no index is given. The summary line says how many functions took each path
(`index mode: N functions resolved by USR, M syntactically`).

A store also keeps the units of every earlier build (another configuration, another branch). IndexStoreDB unions
the units of a file, and a unit written before the file was last edited describes lines that no longer exist:
calls resolve to the wrong callee and functions are not found. sanctuary leaves such units out (a unit named for
the file, `Name.o-<hash>`, older than the file); a file left with no fresh unit is read by name. The run prints
`N stale index units ignored`, and the JSON report has `staleIndexUnits` and `staleIndexFiles`. Rebuild in debug,
from a scratch path only the gate builds into, to index those files again.

Details, limits and the catalog format are in [`docs/index-store.md`](docs/index-store.md).

## Effects

`io` (umbrella over `fs`, `net`, `db`, `env`, `log`), `fs`, `net`, `db`, `clock`, `random`,
`env`, `log`, `nondeterministic`, `sharedState`, `mutableGlobal`, `unsafe`, and `unknown`, the top effect (see "Unknown
effects"). `random` covers `nondeterministic`, and `sharedState` covers `mutableGlobal`.
`a implies b` makes `a` a sub-effect of `b`: declaring `.net` covers a `.weather` call, not the other way round,
and `.io` covers `fs`, `net`, `db`, `env` and `log`. Declare effects in source (`Effect("name", implies: [...])`)
or in config.

A `@Pure` function gives the same result for the same arguments, in every run, and changes nothing its caller can see
except through its `inout` parameters. Two effects exist for that reason:

- **`sharedState`**: a `var` of a class or an actor, a task-local value, an atomic, a task's cancellation, a variable
  that an escaping closure captures. Another holder of the object can change it between two calls, and sees what this
  function writes. An object the function makes itself is private until it is given away, so building a result in a
  local class instance is pure (decision 25).
- **`nondeterministic`**: the iteration order of a `Set` or `Dictionary`, a `hashValue`, the order in which the tasks of
  a group finish. Swift seeds its hashing for each run. A use that does not show the order is pure: `sorted()`,
  `count`, `contains`, `Set(d.values)`, a loop that files each element under its own key or adds up integers. Sorting
  by a property that two elements can share is not one of them: the tied elements stay in the random order
  (decision 26).

```swift
func ranking(_ votes: [String: Int]) -> [String] {
    votes.sorted { $0.value > $1.value }.map(\.key)                       // .nondeterministic: ties
    votes.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.map(\.key)   // pure: the name breaks a tie
}
```

### Containing `unsafe` in dependencies

With `--dependencies all`, every call into a library that touches memory reaches the standard library's pointer
APIs (`withUnsafeBytes`, `UnsafeMutableRawPointer.*`, `bindMemory`, ...), which the catalog marks `unsafe`. A
library that wraps them behind a memory-safe API (a `ByteBuffer`, a database driver) then makes every caller
`unsafe`. `contain_unsafe: dependencies` stops that: `unsafe` that originates inside a dependency package does not
propagate to callers outside that package, as `unsafe` inside a safe abstraction does not in Rust. It is off by
default and trusts the library authors' encapsulation (decision 20 in [`docs/design.md`](docs/design.md)).

- `unsafe` written in the project's own code (a function calling `withUnsafeBytes`) still propagates and is still
  checked. So does `unsafe` that a dependency reaches through a project callback.
- A dependency function annotated `(.unsafe)` is an explicit statement and is not contained.
- Every other effect, and `.unknown`, are unaffected: it fails closed as before.
- `sanctuary why` still shows the hidden origin: the function lists each contained call as `[contained]`, and
  `--show-contained` prints the chain below it.

## Configuration (`.sanctuary.yml`)

```yaml
effects:
  - name: weather
    implies: [net]
catalog:                       # extra known APIs; every entry needs a reason
  - symbol: Foundation.FileManager.currentDirectoryPath   # qualified name (index mode)
    effects: []                # [] means pure
    reason: reads the process working directory only for display
  - symbol: WeatherClient.forecast                           # also valid in syntactic mode
    effects: [weather]
    reason: wraps a weather REST API
  - symbol: "s:10Foundation4DateVACycfc"                  # a raw USR works too (index mode)
    effects: [clock]
    reason: Date()
ignore: ["**/Generated/**"]    # files that are skipped
default_pure: ["Sources/Domain/**"]   # every function there is checked as @Pure
dependencies: none           # none | all | [package names]: infer effects from dependency sources (index mode)
pure_text_conversions: true  # the text-conversion convention; false restores the fan-out (see "Text conversions")
contain_unsafe: none        # none | dependencies: keep a dependency's own unsafe behind its API (see "Containing unsafe")
```

Entries without a reason are rejected. The project's entries come first, then the built-in ones;
all of them appear in the JSON trust report (`catalogEntries`, `builtinEntries`).

## Nodes of the call graph

Functions, initialisers, `deinit`, property getters and setters, `willSet`/`didSet`,
stored-property initialisers, and subscripts and operators (as getter/setter and function
nodes). A read or write of a property or subscript is an edge to its accessors; a write also
runs observers, except in the type's own initialisers. `T(...)` and every `init` of `T` run
`T`'s stored-property initialisers and `deinit`. A lazy, static or global stored property's
initialiser runs on first read. `@Pure`/`@Effects` on a `var` covers all its accessors.

Dispatch: a call to a class method reaches every override. Calls through protocol requirements
follow the rule in "Protocols and dispatch" below. Closures are analysed as part of the enclosing
function, whether or not they run there.

## Closure values

A closure literal body and a function reference (`g(f)`, `map(String.init)`) are charged to the function where they
are written. Calling a value whose origin is known adds nothing, because its effects are already counted where it was
made. Known origin means a function-typed parameter (also through a typealias), a local `let` bound to a closure
literal or key path, and a local `let` bound to a function reference that resolves to a source function or a catalog
entry. So a caller sees the effects of `g` plus the effects of its argument (effect polymorphism, Koka style). A local
`let` that takes a function out of a property, a parameter or an enum's payload adds nothing when it is called either
(see the next section). A local bound to an opaque expression, and a non-function-typed parameter called as a function
stay unknown (`.unknown`).

### Stored closure properties (index mode)

A function value costs where it is obtained. One that is kept in a property is obtained where the property is read, so
`config.clock()`, `run(config.clock)` and `let f = config.clock` all have the effects of every value that `clock` can
hold, and so has `case .run(let f)` for an enum with a function in its payload. That is `.unknown`, unless the analysed
sources show all the values:

- The property is a stored `let`, or a `var` that other modules cannot set, with no accessor, property wrapper or
  `lazy`. It may hold one function, an optional, a collection of functions, or a lock around one of these.
- Every value is a closure literal, a function reference (`Date.init`, `self.record`), `nil`, a parameter, a local
  constant, another such property, or a choice between them (`a ?? b`, `c ? a : b`). The values are the initial value,
  whatever a mention of the property puts in (`x = value`, `xs.append(value)`, `lock.withLock { $0 = value }`), and,
  for a struct that declares no initialiser of its own, the memberwise initialiser's argument at every call. A mention
  that may put in something the source does not show (`inout`, a key path) makes the property `.unknown`.
- A parameter takes the union of its argument at every call site of its function or initialiser (or its default value).
  All call sites must be visible: a function declared `public`, `open` or `package` in the project can be called from
  outside, so it stays `.unknown`; one in a dependency is visible when `--dependencies all` analyses every package. A
  function that implements a protocol requirement, or is used as a value (`map(Hook.init)`), stays `.unknown`.
- A closure that calls a closure parameter of its enclosing function takes that parameter's arguments at every call of the
  function (see "Closure parameters that flow on" below). A closure that calls a local closure or local function, or
  uses the parameter for more than a call, stays `.unknown`.

The effects are those of the sites written inside each value's source, so a closure that runs `Date()` gives the
call `.clock` where it is called, not only where it was written. `sanctuary why` shows the call, then
`closure written at <file>:<line>:<column>`, then the effect inside it. Syntactic mode keeps the stored closure
`.unknown`. The rules rely on the analysed sources being the whole module: a writer in a file that was not
analysed is not seen.

### Closure parameters that flow on (index mode)

A closure parameter is an effect variable. Calling it adds nothing where it is called, because the closure passed in
is charged where it is written, so a chain of forwarding functions (`hop3(op)` to `hop2(op)` to `run(op)`) already
reports the effects of the closure at the outer call. Two places need the variable's value, because the effects must
reach a call that did not write the closure:

- A stored closure whose body calls a closure parameter of its enclosing function (`self.run = { op() }` in an
  initialiser taking `op`): the stored value takes the arguments of `op` at every call of that function. A function
  now counts like an initialiser: it must not be `public`, `open` or `package`, implement a requirement or be used as
  a value.
- A call of a parameter of a closure literal (`forward { conn, giveBack in giveBack(conn) }`): it takes the
  arguments written where the receiving function calls the literal (`operation(conn, giveBack)`), followed through
  every function that forwards `operation` on. Each of those functions must be a source function that nothing
  overrides; the parameter may only be called or passed on as an argument.

A call chain that returns to a function it started from adds nothing new, so recursion and mutual recursion end at the
least fixpoint. Anything else is `.unknown`: a closure that is stored, captured by a local type, shadowed by a local
binding, called through an optional (`op?()`), passed to a function the sources do not define, or whose function has
unseen callers. `sanctuary why` shows the call, then each `closure written at ...` node it reaches.
Decision 22 in [docs/design.md](docs/design.md).

### Macros

The code that a macro writes is analysed like the rest, in index mode, when the build saved it. A build with debug
information does: `sanctuary` reads the folder `swift-generated-sources` in the temporary folder (`$TMPDIR`) that the
build ran with, or the one that `--macro-expansions` names. Each finding is reported at the macro's use.

A macro whose code cannot be read, or whose code does not name everything that the index saw there, is `.unknown`: in
syntactic mode, after a release build, when the file is newer than the saved code, and where the compiler saves none (a
default argument, the initial value of a stored property). If macros show as `.unknown` after a debug build, the folder
was emptied since, as systems do with temporary files: build the target again from clean. A `catalog:` entry for `#name`
or `@Name` vouches for a macro without reading it. `--macro-expansions none` turns the reading off. Decision 29 in
[docs/design.md](docs/design.md).

### SwiftUI (catalog)

SwiftUI is not assumed pure as a whole. `CatalogSwiftUI.swift` ships a catalog checked against one SDK
(`Catalog.swiftUISDK`, shown in each entry's reason in the trust report): constructing a listed view or value
(`Text`, `VStack`, `Button`, `Binding`, ...) and applying a listed modifier (`font`, `padding`, `onAppear`, `task`, ...)
is pure, and `State`, `Binding`, `Bindable`, `Environment` and `FocusState` are local view state. Every other
SwiftUI symbol (`onHover`, `DismissAction`, a view or modifier added later) stays `.unknown`, so a missing entry shows
up in the unknown list. An action closure (`Button` action, `.onAppear`, `.task`, `.onChange`) is charged where it
is written, to the enclosing function like every closure, so `body` reports what its handlers do; a separate
actions summary is not built yet. Decision 23 in [docs/design.md](docs/design.md).

## Async code

Concurrency adds no effects of its own. The rules, which both modes follow:

| Construct | Effect |
|---|---|
| `await f()`, `async let`, `try await`, an actor hop | none; `f`'s own effects count |
| a closure or task body: `Task { }`, `Task.detached { }`, `group.addTask { }` in `withTaskGroup` / `withThrowingTaskGroup`, `MainActor.run { }`, an `async` closure passed to a function | counts for the enclosing function, as every closure does |
| `Task.sleep(for:)`, `Task.sleep(nanoseconds:)`, `ContinuousClock().sleep(for:)` | `.clock` |
| `Task`, `TaskGroup`, `AsyncStream` and its continuation (`yield`, `finish`), checked and unsafe continuations, `withCheckedContinuation` | pure |
| `for await x in s` | the iterator's `next()`: pure for the standard library's sequences, the source `next()` for a source `AsyncSequence` |
| actor-isolated stored state (`await actor.x`, a write inside an actor method) | `.sharedState`; a `let` of an actor is pure |
| `Task.isCancelled`, `Task.checkCancellation()`, `task.cancel()`, `Task.currentPriority` | `.sharedState` |
| `for await x in group`, `group.next()` | `.nondeterministic`, unless the order does not show (see "Effects") |
| a call of a `distributed` method | `.net` |
| a `static var`, a global `var`, `@MainActor var`, even on an actor | `.mutableGlobal`, as anywhere else |
| calling an `async` closure parameter `body()` | none: the closure passed in is charged where it is written (see "Closure values") |

Catalog entries for these APIs carry reasons (`Swift.Task.*`, `Swift.AsyncStream.*`, `_Concurrency.*`,
and others; the standard library demangles `Task`, `AsyncStream` and `MainActor` under `Swift`, and free
functions such as `withTaskGroup` under `_Concurrency`). Limits: a `for await` over a source `AsyncSequence` takes the union of every source
`AsyncIteratorProtocol.next()` (index mode: only when the loop's `makeAsyncIterator()` is a source one;
syntactic mode: whenever any source `next()` exists), so it is imprecise, not unsound. `resume()` with no
arguments on a continuation is an unknown callee in syntactic mode (the name is shared with
`URLSessionTask.resume()`); index mode resolves it.

## Protocols and dispatch

A call that dispatches through a protocol requirement resolves by the requirement's annotation and by
the protocol's access level:

| Requirement | Protocol | Effects of the call |
|---|---|---|
| annotated `@Pure` / `@Effects(...)` | any | the annotation is the bound; each conformance is checked against it; no warning |
| unannotated | `public`, `open` or `package` | `.unknown` (plus the conformances' effects found in the analysed files), and a warning at the call site |
| unannotated | internal, `fileprivate` or `private` | the union of the known conformances and protocol-extension defaults; `.unknown` only when there are none |

The warning reads `call to 'Worker.work()' dispatches through unannotated requirement of public protocol
'Worker'; assuming '.unknown'`, with the note `annotate the requirement with @Pure or @Effects(...)`. A public
protocol can be conformed to from modules the analysis cannot see, so the closed-world union would be
unsound. A call on a concrete type (`Idle().work()`) is not a call through the protocol: it reaches that
implementation only and is not warned. Syntactic mode cannot tell a concrete receiver from a protocol-typed
one (`x.work()` matches by name), so there only a type-qualified call (`Idle.make()`) is concrete.

A conformance belongs to the type at its nested path (`Parent.Iterator`): two nested types with the same simple name
in different parents are two types, so a conformance of one does not make the other a callback target. An
extension is matched by the path as written, and a path that is a suffix of the other (a module prefix, or a
shorter spelling) is joined, which errs towards more targets.
Property, subscript and initialiser requirements follow the same rule, and so does an `open` or `dynamic` member of a
class, which another module can override: `.unknown` until it is annotated.

### Text conversions

By convention, text conversions are pure. The requirements `CustomStringConvertible.description`,
`CustomDebugStringConvertible.debugDescription`, `LosslessStringConvertible.description`, `LocalizedError.errorDescription`,
`.failureReason`, `.recoverySuggestion`, `.helpAnchor` and `Error.localizedDescription` are treated as annotated `@Pure`. The
entry points that reach them are string interpolation, `String(describing:)`, `String(reflecting:)`, `print`, `debugPrint` and
`dump`. A dispatch through them takes that bound and does not fan out to the conformers, so `@Pure` code that formats an
`any Error` or a generic value is clean.

The bound is checked where it is written: a conformance in analysed project source is checked against it, as an annotated
requirement is. A `description` that calls `Date()` gets `UndeclaredEffect` `.clock` at the conformance, with the note
`text conversions are pure by convention`; a `@Pure` caller that interpolates it is not blamed separately. Conformances in
dependencies are trusted. The convention is the assumption `convention: text conversions are pure` (`sanctuary assumptions`
and the JSON trust report list it, with the requirement list). `pure_text_conversions: false` turns it off: the conformers
are fanned out again, and the conformances are not checked against the bound.

## Tests and the mutation suite

`swift test` runs the fixtures plus a mutation suite: every `@Pure`/`@Effects` function in
`Tests/SanctuaryTests/Fixtures/MutationCorpus.swift` gets an effectful statement (`Date()`,
`print`, a global write, a closure, a local getter) inserted at every position of its body and
of each nested block, and the checker must report it; pure insertions must add no error. The suite
runs in both modes. Every mutant costs an analysis, and in index mode a `swiftc -index-store-path` run, so
both modes check every third mutant by default (the default `swift test` stays under about 8 minutes).
`SANCTUARY_FULL_MUTATION=1 swift test` (or the older `SANCTUARY_MUTATION=full`) runs all of them: that is the
merge-time requirement, with 0 misses and 0 false positives.
Index-store tests skip, not fail, when `libIndexStore.dylib` or `swiftc` is missing. The suite
proves the plumbing against the checker's own design; name resolution is covered by the
`UnsoundnessProbes` and `IndexModeTests`.

`Fixtures/Coverage*.swift` hold one fixture per Swift construct a real-world codebase uses (`docs/coverage.md`), each with its
expected effects in trailing `// expect:` comments, checked in both modes by `CoverageTests`.
`Fixtures/Language*.swift` hold the programs behind `docs/language.md`, one to accept and one to reject for each feature
of the language; `LanguageTableTests` keeps the table and the programs in step, and `LanguageSupportTests` fails when
the parser gains a kind of syntax that has no treatment.
`Fixtures/CoverageCorpus.swift` extends the mutation suite to code that runs without a visible call: a
declaration marked `// mutate: a, b` (a framework callback, a wrapper accessor, a builder, `callAsFunction`)
has effects inserted into its body, and the named `@Pure` drivers must report them
(`MutationCallbackTests`). Annotated functions of that file are mutated like the main corpus.

`PrecisionTests.swift` holds the precision cases, each next to a mutation in which the effect is real:
implicit member expressions, `decode(T.self)`, Objective-C class spelling and stale index units. The dependency
suites delete their `dep-*` build folders when the test process exits and report a folder they cannot delete.
The harnesses report infrastructure errors (a store that cannot be read, a missing toolchain) instead of treating
them as a mutant that failed to compile or as a silent skip.

Before a change lands, run `swift test`, `swift format lint --strict --recursive Sources Tests Package.swift` and
`swiftlint lint --strict` from the repository root; line coverage (`swift test --enable-code-coverage`) stays at or
above 90%.

## Dependencies

By default only the files you pass are analysed, and every call into another package is a catalog entry or
`.unknown`. SwiftPM builds dependencies from source, so with an index store the dependencies can be analysed
too:

```sh
sanctuary check --build server --dependencies all Sources
sanctuary check --index-store dir --dependencies swift-nio,postgres-nio Sources    # named packages only
```

or `dependencies: all` (`none`, or a list of package names) in `.sanctuary.yml`; the flag wins and the default
is `none`. The sources are found through SwiftPM's `workspace-state.json` (`<package>/.build`, or the
folder above the index store that has one; `--build-root` names it). Only the files the build compiled are read.

- A dependency function is a call-graph node with inferred effects. It is never checked and never reported:
  only the project's own annotated functions are. Its own `@Pure` or `@Effects(...)` is honoured as a declared
  contract, like any other callee's.
- The catalog is needed only at the boundary, where there is no Swift source: the toolchain (standard library,
  Foundation, Dispatch), C and FFI, and system calls. libc is in the built-in catalog with a reason per entry
  (`socket`, `read`, `kevent`, `open`, `getaddrinfo`, `clock_gettime`, `arc4random`, ...). Any other C symbol is
  `.unknown`, and the diagnostic names it with its Clang module (`CGMP.__gmpz_add(_:_:_:)`); vouch for it with
  `assume:`. The core catalog no longer lists PostgresNIO, SQLKit, swift-nio, AsyncHTTPClient, swift-log or
  Hummingbird: without `--dependencies` they are `.unknown`.
- With `all`, a public protocol that a dependency declares is closed world (every module of the build is
  analysed, so its conformances are known). Callbacks from the library into source (`sorted()` into `<`,
  interpolation into `description`) reach the implementations of the caller's own package only.
- A realistic database or HTTP call infers to a large set (`clock`, `env`, `fs`, `io`, `log`, `net`, `random`,
  `unknown`, ...), because NIO's event loop, logging and connection pool really do all of that and every
  dispatch is the union of the package's implementations. Inference never says `.db`: that is a user effect,
  declared at the seam with `assume:` or `@Effects(.db, unchecked: "...")`.

See [`docs/index-store.md`](docs/index-store.md) for the details, the cost and the limits.

## Known limits

- Both modes: closures are attributed to the enclosing function; a closure read from a property and any function
  value of unknown origin called as `f()` are `.unknown`; a stored closure property is `.unknown` in syntactic mode
  and, in index mode, unless every value it can hold is visible (see "Stored closure properties") (a closure parameter, a
  local bound to a closure or function reference, and a `callAsFunction` receiver are not: see
  "Closure values"). A framework callback into a user conformance is the union of the source
  implementations, filtered by conformance (see `docs/coverage.md`). Multiple violations of one effect in a
  function count once. A property wrapper from outside the analysed files that is not in the built-in list is an unknown
  callee at each use.
- Both modes: a macro whose code was not read is `.unknown` (see "Macros"). So is an Objective-C message or a
  key whose name is a value (`perform(name)`, `value(forKey:)`): it is known only when the program runs. Other than
  that, `docs/language.md` lists every core feature of Swift as covered.
- Traps and termination are not effects: a pure function may stop the program or run forever (`docs/language.md`).
- `docs/coverage.md` lists every Swift construct a real-world codebase uses with its status (`covered`, `covered-io`, `gap`).
- Dependencies: code the build did not compile (another platform, an inactive `#if` branch) is read by name inside
  its own package; a callback from a project call into a dependency type's implementation is not seen (see
  "Dependencies"). Scalar comparisons, metatype `==` and `Int.max` trigger no callback union. A file of a compiled target that the
  build skipped whole is read by name too. Conformances are keyed by the nested type path; a typealias spelled in an
  extension is not resolved, and an extension spelled with a different path than the declaration is joined by suffix.
- Index mode: closed-world dispatch (only implementations in the analysed files are known; a
  conformance in another module is not); members the compiler synthesises for a source type
  (`rawValue`, `allCases`, memberwise members) are pure, and derived `==`, `hash(into:)`, `encode(to:)` and
  `init(from:)` run those of the type's parts; local functions have no index
  symbols, so their bodies count in the enclosing declaration; unknown frameworks are `.unknown`.
- Both modes: an implicit member expression (`.name(...)`) can only name a static member or an enum case, so
  instance methods of that name are not candidates; with neither, it is an unknown callee, never a same-named
  function elsewhere. `decode(T.self)` reaches `T.init(from:)` only when `T` is a toolchain type or a source type
  with its own `init(from:)`, and no generic parameter, associated type or typealias is called `T`; otherwise the
  union of the package's `init(from:)` stays.
- Syntactic mode: see `docs/index-store.md`; it is imprecise, and it can miss a framework call hidden behind a source
  method of the same name when nothing shows the type of the receiver.

Anything the tool cannot model should surface as an unknown callee, not as a pass.

## License

Apache-2.0, see `LICENSE`.
