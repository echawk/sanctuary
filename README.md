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
unchanged and swiftc checks that the spelling resolves.

## Usage

```sh
swift run sanctuary check [--config .sanctuary.yml] [--json report.json] [--report] Sources/
```

Diagnostics use compiler style, `path:line:col: error: ...`, and name the call chain:

```text
Sources/App/A.swift:7:26: error: 'outer()' is @Pure but performs .clock: outer() -> middle() -> inner() -> Date()
```

Exit codes: 0 clean, 1 violations, 2 usage or parse error. `--report` also lists the
inferred effects of every function. `--json` writes declared and inferred effects and
violations per function, plus a trust report (catalog entries, user effects, unknown callees).

Adopting on a legacy module: `--baseline sanctuary-baseline.json --update-baseline` records the
current violations; later runs with `--baseline sanctuary-baseline.json` fail only on new ones.
Entries are keyed by function signature and effect (no line numbers), with a count.

## Effects

`io` (umbrella over `fs`, `net`, `db`, `env`, `log`), `fs`, `net`, `db`, `clock`, `random`,
`env`, `log`, `mutableGlobal`, `unsafe`. `a implies b` makes `a` a sub-effect of `b`:
declaring `.net` covers a `.weather` call, not the other way round. Declare effects in
source (`Effect("name", implies: [...])`) or in config.

## Configuration (`.sanctuary.yml`)

```yaml
effects:
  - name: weather
    implies: [net]
catalog:                       # extra known APIs; every entry needs a reason
  - symbol: WeatherClient.forecast
    effects: [weather]          # [] means pure
    reason: wraps a weather REST API
ignore: ["**/Generated/**"]    # files that are skipped
default_pure: ["Sources/Domain/**"]   # every function there is checked as @Pure
```

Catalog keys, most specific first: `Type.member(labels:)`, `Type.member`, `Type.*`,
`.member(labels:)`, `.member`, and for free functions `name(labels:)`, `name`.
Initialisers use `init`: `Date.init()`.

## How it works, and where it is unsound

sanctuary parses with SwiftParser and has no type information. It builds a call graph over
the checked files, resolving calls by base name and argument labels, then infers effects of
unannotated functions by fixpoint. An annotated callee contributes its declared set.

- A callee with no source in the checked files and no catalog entry counts as `.io`
  ("unknown callee"). Stored closures, closure parameters and existentials are unknown too.
- Overloads that differ only by type, and methods called on values (`x.foo()`), cannot be
  told apart: all functions with that name and labels are assumed possible (a union).
- Protocol dispatch: a call that resolves to an annotated requirement uses only the
  requirement's set. Conformances declared in the same type or extension are checked against it.
  An unannotated requirement is `.io`.
- Member-only catalog entries (`.now`, `.random`, `.map`) match by name on any receiver.
- Closures are analysed as part of the enclosing function, whether or not they run there.
- Not tracked: operators, subscripts, property getters and initialisers, property wrappers,
  `Task` and `defer` ordering. Calls outside functions are ignored.
- `.mutableGlobal` is detected for stored top-level `var`s, stored `static var`s and
  `nonisolated(unsafe) let`s, by name, unless a local or parameter shadows the name.
- Memberwise initialisers of types in the checked files are pure.

Anything the tool cannot model should surface as an unknown callee, not as a pass.

## License

Apache-2.0, see `LICENSE`.
