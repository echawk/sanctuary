# sanctuary design decisions

The rules the checker follows, and why. The numbers are stable identifiers: source comments cite them
("decision 17"). Numbers not listed here belong to decisions outside sanctuary's scope.

| # | Decision | Rule |
|---|---|---|
| 12 | Async code | sanctuary supports async code (`async let`, task groups, `Task {}`, actors, continuations), so it can run on a whole codebase, not only on synchronous helpers. |
| 13 | Required annotations | sanctuary itself, not a linter, enforces annotation coverage: `require_annotations` globs in `.sanctuary.yml`. A declaration there without `@Pure` or `@Effects` gets `MissingEffectAnnotation`. |
| 14 | Diagnostics | Diagnostics feel like swiftc: `error:`/`warning:`/`note:`, diagnostic groups `[#Group]`, `-Werror <group>`, `-Wwarning <group>`, `-warnings-as-errors`, `-suppress-warnings`, notes with the effect path. |
| 16 | Unannotated protocol requirements | `public`/`open` protocols take the worst case, since other modules may conform. Internal protocols take the union of the known conformances. Annotated requirements bound every conformance, and each source conformance is checked against the bound. A call through an unannotated public requirement emits `[#UnannotatedProtocolRequirement]`, suggesting an annotation. |
| 17 | Fail closed, with explicit assumptions | (1) `.unknown` is the top effect and implies every effect. Unknown callees, unanalysed libraries, unannotated public requirements, closures of unknown origin and unmodelled constructs are `.unknown`, which only `@Effects(.unknown)` accepts. `.io` means known I/O only. (2) `-strict-effects=minimal\|targeted\|complete` chooses how strict that is; migrate with `targeted` plus `--baseline`. (3) Escape hatches carry a mandatory reason: `@Pure(unchecked: "...")`, `@Effects(.db, unchecked: "...")`, and `assume:` entries in `.sanctuary.yml`, for C/FFI symbols as well as Swift ones. The user owns each assumption. (4) The guarantee: for every `@Pure` or `@Effects` function, every effect reachable through analysed source is declared; the only assumptions are those in the trust report (catalog entries, conventions, `unchecked` annotations, `assume` entries and documented model limits). `sanctuary assumptions` lists them, and a violation whose path crosses one gets a note naming it. |
| 18 | Catalog scope | The built-in catalog covers only what ships with the Swift toolchain: the standard library, `_Concurrency`, Foundation, Dispatch, Synchronization, os, and the platform's libc. Third-party packages are analysed from their sources (`--dependencies`), not catalogued. What inference cannot see through (C libraries, hooks behind stored closures) is `.unknown` until the project vouches for it with `assume:`. A library may also annotate its own source or ship its own `.sanctuary.yml`. A SwiftPM command plugin and build-tool plugin are planned; `include:` of shared assumption files is not implemented yet. |
| 19 | Text conversions | `description`, `debugDescription` and the `LocalizedError` strings are pure by convention, so formatting an `any Error` or a generic value does not fan out to every conformer. Conformances in analysed source are still checked as `@Pure`. `pure_text_conversions: false` restores fail-closed. The convention is listed in the trust report. |
| 20 | Contained `unsafe` in dependencies (opt-in) | `contain_unsafe: dependencies` (default `none`): `unsafe` that originates inside a dependency package does not propagate to callers outside that package. **Trusted:** the library author's encapsulation of memory-unsafe code behind a memory-safe API, as with Rust `unsafe` in a safe abstraction; nothing checks that a `ByteBuffer` or a database driver really is safe. **Why opt-in:** it is a trust assumption the user must choose, and the default keeps decision 17 unchanged. Without it, `--dependencies all` makes almost every function `unsafe`, because the stdlib and NIO pointer APIs sit under every buffer and database call. **Scope:** only `unsafe`. `unsafe` in the project's own code (or reached through a project callback) still propagates and is checked; every other effect and `.unknown` propagate as before (fail closed); a dependency function that is itself annotated `@Effects(.unsafe)` stays unsafe, because its author said so. Inside the package the effect is kept under an internal name, so a dependency function still reports `unsafe` for its own package. **Visibility:** `sanctuary why` lists each contained edge as `[contained]`, and `--show-contained` prints the hidden chain; hidden origins are never dropped from the graph, only from the callers' sets. |

## Precision without unsoundness

Each precision rule narrows what a call can reach only where the narrowing is provable. A call that cannot be
resolved becomes `.unknown`; it never takes the effects of a same-named function elsewhere. Examples: an implicit
member expression can only name a static member or an enum case; `decode(T.self)` with a concrete `T` reaches only
`T.init(from:)`; comparisons of toolchain scalars and metatypes run no source `==`. Stale index units, those older
than their source file, are ignored, and their file is read by name. Every such rule has a fixture test next to
a mutation in which the effect is real and must still be caught.

## Escaping closures

A closure that escapes (stored in a property, passed to an initialiser) is charged where it is built. A later call
through the stored property cannot know its origin, so it is `.unknown` unless the property is the subject of an
`assume:` entry. A decoder or encoder handed to `init(from:)` or `encode(to:)` is charged the same way.
