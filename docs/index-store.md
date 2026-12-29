# Index-store mode

`sanctuary check --index-store <dir>` or `--build <package>` replaces name-based call resolution
with the compiler's own: the Swift index store written by a debug build.

## Getting an index

- `--build <package> [--target <name>]` runs the `swift build` of the active toolchain (`xcrun` on macOS, the `PATH` on Linux),
  as `swift build --package-path <package> -c debug`
  (no extra flags, so an up-to-date package is not rebuilt), then looks for the store the build
  wrote: `<package>/.build/out`, `.build/debug/index/store` or `.build/<triple>/debug/index/store`,
  newest first. Nothing in the package is modified; `.build` is where SwiftPM already writes.
- `--index-store <dir>` uses a store you built yourself (`swiftc -index-store-path dir ...` or
  `swift build -Xswiftc -index-store-path -Xswiftc dir`).
- The reader is `libIndexStore` from the active toolchain: the folder of `swift`, then `../lib/libIndexStore.dylib`
  (`.so` on Linux). If it is missing the run fails with exit 2 and a message naming
  the path it tried; `SANCTUARY_INDEXSTORE_LIB=/path` overrides it. Package dependency:
  `swiftlang/indexstore-db`, pinned to a commit (`release/6.4.4`; the repository has no semver tags).
  It needs macOS 14, or Linux with `-Xcxx -fblocks`.
- `<paths...>` must be the files that the build compiled. Files missing from the store are analysed
  syntactically (summary line, `report.index.functionsSyntactic`). A function in an indexed file whose definition
  the store does not have at its position is read by name too, and counted apart (`functionsUnmatched`).
- **Stale units.** A store keeps the units of every earlier build next to the current ones: the swiftbuild
  backend writes `.build/out` for every configuration, and a unit is only replaced by a build with the same output
  path. IndexStoreDB unions all units of a file, so after an edit (or a branch switch) the old unit puts symbols
  at lines that no longer hold them: a call resolves to whatever sat there before, and functions are not found
  (on a real-world codebase this was 635 functions read by name and 90 false `UndeclaredEffect` errors). sanctuary judges the units
  named for a file (`Name.o-<hash>`): one older than the file's modification time is stale. The store is opened a
  second time through a scratch copy of its unit folder without them, a file left with no fresh unit is read by name, and
  the run says so (`N stale index units ignored`; JSON `staleIndexUnits`, `staleIndexFiles`). The conservative
  direction: a file touched without a change loses its index until the next build, never the reverse. To keep the
  index of a gate fresh, build into a scratch path that only the gate uses.
- Temporary files (IndexStoreDB's database, the demangler input) go under `--scratch`, by default
  `<store>/../sanctuary-scratch`, and are removed after the run.
- `sanctuary dump-index <store> <files>` prints every occurrence the store has for the files (name,
  kind, roles, USR, relations). Use it to debug a resolution.

## How calls are resolved

1. Each file's occurrences are read from the store. A definition at a node's position (a function's
   name, an accessor keyword, an `init`/`deinit` keyword, a property's name) gives the node its USR.
2. Every occurrence with a call, read, write or function-reference role is attributed to its container
   (`calledBy`, else `containedBy`), so calls that the syntax hides (string interpolation, `for in`,
   literals, implicit accessor calls) are seen. Occurrences outside any known container are counted
   (`occurrencesUnattributed`).
3. The callee USR is expanded with every symbol that overrides it or implements it (`overrideOf`
   relations, transitively) and mapped to nodes. An initialiser is expanded when the call does not name the type it makes
   (decision 27).
4. A callee with no source node is looked up in the catalog by qualified name, derived from the USR:
   Swift USRs are demangled by the toolchain's `swift-demangle` in one batch; Objective-C and C USRs are
   parsed (`c:objc(cs)NSFileManager(im)currentDirectoryPath` is `Foundation.FileManager.currentDirectoryPath`,
   `NSTask` is `Foundation.Process`). No entry means `.unknown`, counted in the trust report.
5. The index records what a macro's code uses and declares at the `#` or `@` of the macro's use. When the code itself is
   at hand (decision 29), each such symbol goes to the name in the code that spells it, and steps 1 to 4 apply to it.
6. Calls the index does not record (a closure parameter called as `f()`, a stored closure) are found
   syntactically and are `.unknown`, except calls of local functions, whose bodies already count in
   the enclosing declaration.

## Catalog

Keys are qualified names with or without the call signature: `Foundation.Date.init()`,
`Foundation.FileManager.currentDirectoryPath`, `Swift.print(_:separator:terminator:)`. Lookup tries,
in order, for each of the project's entries and then the built-in ones:

1. exact: `Module.Type.member(sig)`, `Module.Type.member`, then with leading components dropped
   (`Type.member(sig)`, `Type.member`), and for a free function `member(sig)`, `member`;
2. the project's wildcards `Module.Type.*`, `Type.*` (nested types also match an enclosing type's wildcard);
3. built-in member overlays that add an effect on any receiver (`.random`, `.now`, `.info`): the only
   bare-name entries index mode consults, because they can only add effects;
4. built-in wildcards: `Swift.*` is pure, apart from the exact and overlay entries above it (printing,
   randomness, clocks, `CommandLine`, unsafe memory), and a list of pure owner types and protocols;
5. a raw USR as the key (`s:...`, `c:...`) is checked first of all.

Bare member-name entries (`.map`, `.count`) are the syntactic fallback only. The built-in entries that
carry a reason are `Catalog.documented`. They appear next to the project's in the JSON trust report.

## Dispatch

- Class method call: the method and all overrides in the analysed files.
- Protocol requirement call: see "Protocols and dispatch" below.
- A requirement of a protocol declared outside the sources (`Hashable.hash(into:)`) fans out to source
  implementations; it adds the catalog's entry for the requirement, or `.unknown` when there is neither an
  implementation nor an entry.
- Memberwise and implicit initialisers have no node: construction edges to the type's stored-property
  initialisers and `deinit`.

## Protocols and dispatch

The callee USR of a call through a protocol is the requirement; `overrideOf` relations (transitively)
add every implementation and protocol-extension default in the analysed files. The call then resolves by
the requirement's annotation and the protocol's access modifier (read from the declaration):

- **Annotated** (`@Pure`, `@Effects(...)`): the requirement alone is the target; each implementation is
  checked against it. No warning.
- **Unannotated, `public` / `open` / `package` protocol**: the effects of the call are `.unknown` and a warning
  is emitted at the call site (`call to 'Worker.work()' dispatches through unannotated requirement of public
  protocol 'Worker'; assuming '.unknown'`). The known implementations stay targets as well, so the report names them.
- **Unannotated, internal / `fileprivate` / `private` protocol**: the union of the known implementations;
  `.unknown` when there are none.
- **A call on a concrete type** (`Idle().work()`): the callee USR is the implementation, not the
  requirement, so it reaches that implementation only and is never warned. Syntactic mode cannot see the
  receiver's type, so it matches by name; only a type-qualified call is concrete there.

The access level is looked up by the protocol's simple name in the analysed files. Property, subscript and initialiser
requirements follow the same rule.

## Async code

Calls the index records for async code resolve like any others, so `await`, `async let`, task-group
bodies, `Task { }`, `Task.detached { }`, `MainActor.run { }` and continuation closures contribute their
callees to the enclosing function. Qualified names to know when writing catalog entries: the standard
library demangles `Task`, `TaskGroup`, `AsyncStream` (and its `Continuation`), `CheckedContinuation` and
`MainActor` under `Swift` (`Swift.AsyncStream.Continuation.finish()`), while free functions live in
`_Concurrency` (`_Concurrency.withTaskGroup(of:returning:isolation:body:)`); extension members show as
`Swift.Task.sleep(for:tolerance:clock:)`. `Swift.Task.sleep` is `.clock`, and wins over the `Swift.Task.*`
wildcard because exact entries are tried before wildcards.

`for await x in s` is recorded as an implicit reference to `makeAsyncIterator()` and to the default
`AsyncIteratorProtocol.next(isolation:)`, which is a different symbol from the iterator's own `next()`
and has no relation to it. When the same loop calls a source `makeAsyncIterator()`, every source
`next()` of an `AsyncIteratorProtocol` conformance is added as a possible callee (a union: the index does
not say which iterator type the loop uses). Over a standard-library sequence nothing is added.

## Unsoundness that remains

- Closed world: only files you analyse contribute implementations.
- A framework function that calls back into a source conformance in a way the callback list does not have
  (`FrameworkCallbacks.swift`).
- Closure parameters, local `let` closures and function references are charged where they are written, so
  index mode does not flag their calls as unknown. A local type declared in a function has no index symbols
  either; its members count in the enclosing declaration and in themselves.
- Local functions and closures have no index symbols; their effects are attributed to the enclosing
  declaration (conservative for calls, but also for functions that are never called).
- Compiler-synthesised members of source types are pure, apart from what the derived `==`, `<`, `hash(into:)`,
  `encode(to:)` and `init(from:)` run in the parts of the type.
- Unknown framework APIs are `.unknown`; catalog coverage of Foundation is partial.

## Syntactic mode, for comparison

Resolves by base name and labels; unions all candidates. Misses a framework call hidden behind a source method with
the same name and labels when nothing shows the type of the receiver (`handles.newest().write(data)` with an
unrelated `Cache.write(_:)`); index
mode catches it (`UnsoundnessProbes`). A member that neither the sources nor the catalog have is `.unknown`.

## Dependencies

SwiftPM builds dependencies from source, so their symbols are in the same index store as the project's, and
their sources are on disk. `--dependencies all|none|<names>` (or `dependencies:` in `.sanctuary.yml`; the flag
wins; default `none`) analyses them too, so a call into PostgresNIO, swift-nio or Hummingbird resolves to
source and gets inferred effects instead of a catalog entry or `.unknown`.

- **Where the sources come from.** `workspace-state.json` of the SwiftPM scratch folder (`<package>/.build`, or the
  nearest folder above the index store that has one; `--build-root` names it). It lists every resolved package:
  a remote one lives in `checkouts/<name>` with its git revision, a package at a local path is used in place.
  Only files the build compiled are analysed (the index has occurrences for them); tests, examples and the
  platform-specific files the build skipped are not. A name that matches no package is an error.
- **What a dependency function is.** A graph node with inferred effects. It is never checked: no violation, no
  `MissingEffectAnnotation`, no `default_pure` and no dispatch warning is reported at a location in a dependency
  file, and `--report` lists only the project's functions (the JSON report has every function, with `package`
  set for dependencies). Only the project's own annotated functions are checked.
- **Annotations in a dependency** are honoured as declared contracts: a callee declared `@Effects(.db)` is `.db`
  to its callers whatever its body does (as for the project's own functions), and `unchecked:` shows in the
  trust report. A dependency's `.sanctuary.yml` is not read yet.
- **Name-based facts are per package.** A project function is matched by name only against the project, a
  dependency function only against its own package, so `==`, `next`, `init` and `description` of unrelated
  packages never join. The same holds for the callback unions (see below).
- **Protocols declared in a dependency are closed world under `all`.** With every module of the build analysed, the
  conformances of a public protocol that a dependency declares are all known, so a call through its unannotated
  requirement is the union of the implementations (and `.unknown` only when there is none) and raises no
  `UnannotatedProtocolRequirement` warning. With a list of packages, such a protocol is open as before.
  A public protocol of the project stays open.

### The boundary

What has no Swift source is the boundary, and it stays in the catalog or `.unknown`:

1. The toolchain: the standard library, `_Concurrency`, Foundation, Dispatch, Synchronization, `os`.
2. C and FFI. A call to a C function (a `c:` USR) with no entry is `.unknown`, and the leaf of the effect path
   names it with its Clang module (`CFixture.fixture_add(_:_:)`). The module is read from the declaration
   occurrence in the index, so `assume:` works on a real C symbol: `CFixture.fixture_add`, `CFixture.fixture_*`
   or the USR `c:@F@fixture_add`. Reading C data (a struct field, an enumerator, an object-like macro such as
   `AF_INET`) and building an imported C struct (`__C.stat.init()`) run no code and are pure.
3. System calls. libc ships with the platform, so `socket`, `connect`, `read`, `write`, `epoll_*`, `kevent`,
   `open`, `close`, `getaddrinfo`, `clock_gettime`, `arc4random` and some 270 more are in the built-in catalog
   with a reason (`Catalog.libcDocumented`, listed by `sanctuary assumptions --all`): `net` for sockets, `io`
   for descriptor and polling calls (the descriptor may be a file or a socket), `fs`, `clock`, `random`, `env`,
   `log`, `unsafe`, and pure for locking and conversions.

The core catalog no longer lists PostgresNIO, SQLKit, sqlite-kit, NIO bootstraps, AsyncHTTPClient, swift-log or
Hummingbird. Without `--dependencies` those libraries are `.unknown`; the project may list them under `catalog:`
or `assume:`.

Where an `assume:` entry is looked up, by kind of symbol. Before this change only the first row was; the other three
were skipped because the symbol has source, or no occurrence of its own, so the entry was never consulted:

| Symbol | Looked up | Spelling (see the README table) |
|---|---|---|
| no source: C function, toolchain symbol | at the call occurrence, by qualified name or USR | `CFixture.fixture_add`, `c:@F@fixture_add`, `Pfx*` |
| Swift function, initialiser or requirement with source (a dependency, or any requirement) | before the solve, on the node: it is given the entry's effects as a declared bound | `Module.Type.member(label:)` |
| stored closure property, global or static called as a function | at the call site, by the property's name (the index has the property, not a callee) | `Type.property`, `Module.global` |
| standard-library requirement implemented by project types | at the call occurrence, and again on every project conformance (`ix.overriders`) | `Sequence.withContiguousStorageIfAvailable` |
| call in a `#if` branch the build skipped, or in a file outside the index | by name, with no receiver type | `.member` only |

The module-qualified names of source symbols come from demangling their USRs, which costs one `swift-demangle` run
over the dependency functions, requirements and called stored properties; it is skipped when the config has no
`assume:` entry. Which entries answered a lookup is recorded, so `sanctuary assumptions` can warn about the rest.

### Callback unions are scoped to a package

`sorted()`, `Set.insert`, string interpolation and `JSONEncoder` call back into source (`<`, `hash(into:)`,
`description`, `encode(to:)`), and the same holds for a call through a toolchain protocol (`Equatable.==`). The
callee is the union of every implementation, which was fine for one project and is not for 30 packages (every
interpolation would call every `description` of every dependency). A call from package P reaches the
implementations in P only, the project being one package. A project call that makes a library call a
dependency type's implementation (a project `Set<SomeNIOType>`) is therefore not seen.

A call whose callee is a concrete scalar of the toolchain (`Int.==`, `String.<`), a metatype comparison, `Int.max`
or a subscript other than `Dictionary`'s key lookup triggers no callback: it cannot reach a source `==`, `<`,
`hash(into:)` or `next()`. A `#if` twin (the node of an uncompiled branch with the same name) is only
joined to a callee of its own file. `docs/coverage.md` lists what stays imprecise.

### Cost

On `server/` (6.4k project functions, 26k dependency functions in 2.3k files) with a release build of the tool:
index open 7 s, analysis 7 s, about 14 s and 870 MB in all (5 s and 310 MB without dependencies). A debug build is
about 4 times slower (63 s). Files are parsed on all cores, in chunks. There is no summary cache: it would have
to analyse the dependencies without the project, and so lose the calls from dependency code into project
conformances, which a full run sees.
