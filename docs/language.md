# Swift language coverage

What sanctuary does with each core feature of Swift, in the order of *The Swift Programming Language* (Swift 6.2). Every
row names programs that must pass as pure and programs that must be rejected; they are in
`Tests/SanctuaryTests/Fixtures/Language*.swift` and run in both modes, except those of the newest syntax.
`LanguageTableTests` checks that each program exists, that its expectation says what the row says, that no program is
missing here, and the counts below.

**Covered: 137. Open: 1.**

- *Covered*: the effects are found. Without an index, names stand for types, so a call may also get the effects of
  another declaration of the same name, or `.unknown`, and good code can be rejected. One case can let bad code pass: a
  framework method called on a value whose type the sources do not show, when a source method has the same name.
- *Open*: not analysed. Such code is `.unknown` or stops the run, so it never passes as pure.

A construct that is not in this table at all is `.unknown` too: the list of syntax the analysis knows is closed
(`LanguageSupport.swift`, design decision 24), and a test compares it with every kind the parser can produce.

## The Basics and Basic Operators

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| Constants, variables, type annotations | initial values are charged where they are written | `constantsOK` | `constantsBad` | covered |
| Numeric types and conversions | pure; a conversion that traps is a limit, below | `conversionOK` | `conversionBad` | covered |
| Type aliases | read through | `aliasOK` | `aliasBad` | covered |
| Tuples | each element is charged | `tupleOK` | `tupleBad` | covered |
| Optionals, `if let`, `guard let`, `??`, `!` | the right side of `??` counts | `optionalOK` | `optionalBad` | covered |
| Assertions and preconditions | the condition counts | `assertsOK` | `assertsBad` | covered |
| Assignment and compound assignment | both sides count | `compoundOK` | `compoundBad` | covered |
| Arithmetic, comparison, logical operators | an operand that may be skipped still counts | `arithmeticOK` | `shortCircuitBad` | covered |
| Bitwise and overflow operators | pure | `bitwiseOK` | `bitwiseBad` | covered |
| Ternary conditional | both branches count | `ternaryOK` | `ternaryBad` | covered |
| Ranges | pure | `rangeOK` | `rangeBad` | covered |
| Identity operators and `ObjectIdentifier` | `===` is pure; an address that becomes a number is `.nondeterministic` | `identityOK` | `identityBad` | covered |
| Discarded values (`_ = x`) | the value counts | `discardOK` | `discardBad` | covered |

## Strings, literals and collections

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| Strings, substrings, indices | pure; the machine's language is `.env` | `stringOK`, `indexOK` | `localeBad`, `indexBad` | covered |
| String interpolation, multiline strings | each part counts | `interpolationOK`, `multilineOK` | `stringBad`, `interpolationBad` | covered |
| Number, Boolean, `nil`, array and dictionary literals | pure, or the initializer of the source type they make | `literalPlainOK`, `literalOK` | `literalBad`, `literalStringBad`, `literalArrayBad` | covered |
| Regular expression literals | pure | `regexOK` | - | covered |
| Arrays | each element counts | `arrayOK` | `arrayBad` | covered |
| Sets | an answer that shows the order is `.nondeterministic` | `setOK`, `setLoopOK` | `setOrderBad`, `setLoopBad`, `statefulBad` | covered |
| Dictionaries | as sets | `dictionaryOK`, `tallyOK` | `dictionaryBad` | covered |
| Sums over an unordered collection | integers add up the same in any order, floating-point numbers do not | `sumOK`, `loopSumOK` | `sumBad`, `loopSumBad` | covered |
| Sorting an unordered collection | an order with ties keeps the random order of the tied elements | `sortedOK`, `sortedChainOK` | `sortedTiesBad`, `largestTieBad` | covered |
| Hashing (`hashValue`, `Hasher`) | seeded for each run: `.nondeterministic` | - | `hashBad`, `hasherBad` | covered |

## Control Flow

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| `if` and `else` | conditions and branches count | `ifOK` | `ifBad` | covered |
| `if` and `switch` as values | as statements | `ifValueOK` | `ifValueBad` | covered |
| `guard` | the condition counts | `optionalOK` | `guardBad` | covered |
| `switch`, ranges, `where`, `fallthrough` | every case counts | `switchOK`, `tupleSwitchOK` | `switchBad`, `tupleSwitchBad` | covered |
| Expression patterns (`~=`) | a source `~=` runs | `switchOK` | `patternBad` | covered |
| Enum case, optional and binding patterns | `if case`, `guard case`, `for case`, `while let` | `ifCaseOK`, `forCaseOK` | `ifCaseBad`, `forCaseBad`, `whileLetBad` | covered |
| Type-casting patterns | the body counts | `isPatternOK` | `isPatternBad` | covered |
| `for`-`in` | runs `makeIterator()` and `next()` of a source sequence | `loopSequenceOK` | `sequenceLoopBad` | covered |
| `while` and `repeat` | condition and body count | `whileOK` | `whileBad`, `repeatBad` | covered |
| Labels, `break`, `continue` | no effect of their own | `labeledOK` | `labeledBad` | covered |
| `defer` | counts in the function around it | `deferOK` | `deferBad` | covered |
| `do` scopes | read through | `doOK` | `doBad` | covered |
| `#available` | the compiler's check of the system version is taken as constant | `availableOK` | - | covered |

## Functions

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| Parameters, labels, results | a call takes the effects of the callee | `trailingOK` | `trailingBad` | covered |
| Default arguments | charged to the function that declares them | `defaultOK` | `defaultBad`, `usesDefaultBad` | covered |
| Variadic parameters | each argument counts | `variadicOK` | `variadicBad` | covered |
| `inout` | writes to the caller's variable are visible in the signature and pure | `inoutOK` | `inoutBad` | covered |
| Overloads | the index names the overload; by name, the union of those that accept the labels | `overloadOK` | `overloadBad` | covered |
| Nested functions | count in the function around them | `nestedOK` | `nestedBad` | covered |
| Recursion | least fixpoint over the call graph | `recursionOK` | `recursionBad` | covered |
| Functions as values | charged where the function is named | `referenceOK` | `referenceBad`, `functionResultBad`, `instanceMethodValueBad`, `unboundMethodBad` | covered |
| Functions kept in arrays, dictionaries, optionals | a call of a value the sources do not show is `.unknown` | `optionalCallbackOK`, `calledElementOK`, `calledChoiceOK` | `inArrayBad`, `calledFirstBad`, `calledResultBad` | covered |
| Parameter packs | as generics, for each element | `packOK` | `packBad` | covered |
| `Never` | pure; a trap is a limit, below | `neverOK` | - | covered |

## Closures

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| Closure expressions and trailing closures | charged where they are written | `closureOK`, `trailingOK` | `closureBad`, `closureLocalBad`, `closureCalledBad`, `trailingBad` | covered |
| Closure parameters | a call of one adds nothing: the caller pays for what it passes | `typedClosureOK` | `closureBad` | covered |
| Closures that are returned | charged where they are written | `returnedOK` | `returnedBad` | covered |
| Captured variables | `.sharedState` when the closure can outlive the call | `captureOK` | `captureBad`, `captureNamedBad`, `captureFunctionBad`, `captureEscapingBad` | covered |
| Capture lists | a copy is not shared; its value counts | `captureCopyOK`, `weakCaptureOK` | `captureListBad` | covered |
| Autoclosures | charged where they are written | `autoclosureOK` | `autoclosureBad` | covered |
| Stored closures | the effects of every value the property can hold, or `.unknown` when one is out of sight (decision 21) | - | `storedBad`, `storedLoudBad` | covered |
| Stored closures passed on or bound to a name | charged where the property is read (decision 28) | `passStoredOK`, `copyStoredOK` | `isSetBad`, `passStoredBad`, `bindStoredBad`, `mapStoredBad` | covered |
| Closures stored by a method | each call of the method shows a value | - | `slotQuietBad`, `slotLoudBad`, `slotOpaqueBad` | covered |
| Closures in stored arrays and dictionaries | what is appended, inserted or assigned | `countOK`, `runNamedOK` | `runAllBad`, `loopAllBad`, `runHiddenBad` | covered |
| Closures in an enum payload | charged where a pattern takes them out | `payloadOK` | `payloadBad`, `payloadUnseenBad` | covered |
| Closures in a lock (`Mutex`) | what the bodies of `withLock` put in, and `.sharedState` for the lock | - | `lockedStoreBad`, `lockedQuietBad`, `lockedLoudBad` | covered |

## Enumerations, Structures and Classes

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| Enumerations, payloads, raw values, `CaseIterable`, `indirect` | payload values count | `enumOK`, `payloadNoDefaultOK` | `enumBad`, `enumMemberBad`, `enumStaticBad`, `payloadDefaultBad` | covered |
| Structures | values: a change is visible only to their owner | `structOK` | `structBad` | covered |
| Classes | reading or writing a stored `var` is `.sharedState` | `classConstantOK` | `classWriteBad`, `classReadBad`, `classMethodBad`, `classInsideBad` | covered |
| Objects made in the function | their state is private until they are given away | `classFreshOK` | `classFreshLeakBad` | covered |
| Nested types | read through | `nestedTypeOK` | `nestedTypeBad` | covered |
| Types declared in a function | their members count in that function too | `localTypeOK` | `localTypeBad` | covered |

## Properties, Methods and Subscripts

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| Stored properties | pure in a structure | `storedOK` | `initPropertyBad` | covered |
| Lazy properties and variables | the initial value counts at each read | `lazyLocalOK` | `lazyBad`, `lazyLocalBad` | covered |
| Computed properties | getter and setter are separate | `getterOK` | `computedBad`, `setterBad` | covered |
| `_read` and `_modify` accessors | as getter and setter | `accessorReadOK` | `accessorModifyBad` | covered |
| `init` accessors | run by an initialiser that sets the property, the memberwise one included | `initAccessorOK` | `initAccessorBad`, `initAccessorMemberwiseBad` | covered |
| Property observers | run for every write, `inout` use included | `storedOK` | `observerBad`, `observerInoutBad`, `overriddenObserverBad` | covered |
| Property wrappers | `init`, `wrappedValue` and `projectedValue` run | `wrapperOK` | `wrapperReadBad`, `wrapperWriteBad`, `wrapperProjectedBad`, `wrapperLocalBad`, `wrapperParameterBad` | covered |
| Type properties and globals | `let`: its initial value counts at each read; `var`: `.mutableGlobal` | `storedOK` | `staticLetBad`, `staticVarBad`, `globalLetBad`, `globalVarBad` | covered |
| Instance, mutating and type methods | as functions | `structOK`, `selfTypeOK` | `structBad`, `classMethodBad` | covered |
| Subscripts | accessors, closure arguments and type subscripts | `subscriptOK` | `subscriptReadBad`, `subscriptWriteBad`, `subscriptClosureBad`, `subscriptStaticBad` | covered |
| Generic subscripts | as generic functions | `whereOK` | `genericSubscriptBad` | covered |
| Key paths | the getter or setter is charged where the key path is written | `keyPathOK`, `keyPathReadOK` | `keyPathWriteBad`, `keyPathGetterBad` | covered |
| Optional chaining | each link counts | `chainOK` | `chainBad` | covered |

## Inheritance, Initialization and Deinitialization

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| Overriding, `super`, `final` | a call takes the effects of every override | `finalOK` | `overrideBad`, `overridePropertyBad`, `overrideClassBad`, `classPropertyBad` | covered |
| `open` and `dynamic` members | another module may replace them: `.unknown` until annotated | `publicMethodOK` | `openMethodBad`, `openPropertyBad`, `dynamicBad` | covered |
| Initializers: failable, delegating, `required` | stored values count, those of a subclass too | `initOK` | `initConvenienceBad`, `initPropertyBad`, `initClosureBad`, `superInitBad`, `inheritedInitBad`, `inheritedPartsBad` | covered |
| Initializers called through a metatype or `Self` | every subclass and conforming type may be made | - | `metatypeInitBad`, `selfInitBad`, `initRequirementBad` | covered |
| Deinitializers | charged where the object is made, and where a value the caller owns is dropped | `deinitReadOK` | `deinitBad`, `deinitNestedBad`, `deinitEmptiedBad`, `deinitOverwrittenBad`, `deinitPropertyBad`, `deinitPayloadBad`, `deinitRemovedBad` | covered |

## Error Handling

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| `throw`, `throws`, typed throws | a thrown error is a result, not an effect | `throwsOK`, `typedThrowsOK` | `typedThrowsBad` | covered |
| `try`, `try?`, `do`-`catch` | both paths count | `throwsOK` | `tryBad`, `catchBad`, `catchBodyBad` | covered |
| `rethrows` and `Result` | read through | `rethrowsOK`, `resultOK` | `rethrowsBad`, `resultBad` | covered |

## Concurrency

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| `async` and `await` | suspending is no effect | `awaitOK` | `awaitBad`, `sleepBad` | covered |
| `async let` | the child's effects count | `asyncLetOK` | `asyncLetBad` | covered |
| Task groups | the children's effects count; the order in which they finish is `.nondeterministic` | `groupOK` | `groupBad`, `groupOrderBad`, `groupFirstBad` | covered |
| `Task` and `Task.detached` | the body counts where it is written | `taskOK` | `taskBad` | covered |
| Cancellation and priority | another task decides: `.sharedState` | - | `cancelledBad` | covered |
| Asynchronous sequences | `makeAsyncIterator()` and `next()` run | `asyncSequenceOK` | `asyncSequenceBad` | covered |
| Actors | reading or writing their state is `.sharedState` | `actorConstantOK` | `actorReadBad`, `actorCallBad`, `actorIsolatedBad` | covered |
| Global actors and `nonisolated` | isolation is no effect, the state is | `globalActorOK`, `mainActorOK` | `globalActorBad`, `nonisolatedUnsafeBad` | covered |
| Task-local values | `.sharedState` | - | `taskLocalBad` | covered |
| Continuations | read through | `continuationOK` | `continuationBad` | covered |
| Locks and atomics | the state they guard is `.sharedState`; locking itself is not | `lockOK` | `lockTryBad` | covered |
| Distributed actors | a distributed call is `.net` | - | `distributedBad` | covered |

## Protocols, Extensions and Generics

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| Requirements: methods, properties, subscripts, initializers | the union of the conformances, or `.unknown` for a public protocol without an annotation (decision 16) | `requirementOK`, `mutatingOK` | `requirementBad`, `requirementStaticBad`, `staticRequirementBad`, `requirementSubscriptBad`, `requirementSetterBad`, `requirementStoredBad`, `mutatingBad`, `publicMethodBad`, `publicPropertyBad`, `publicSubscriptBad` | covered |
| Inheritance, composition, class-only and listed conformances | followed | `requirementOK` | `inheritedProtocolBad`, `compositionBad`, `classProtocolBad`, `listedConformanceBad` | covered |
| Protocol extensions and default implementations | followed | `extensionOK` | `defaultImplementationBad`, `selfConstraintBad` | covered |
| Extensions | members count as those of the type | `extensionOK` | `extensionBad`, `extensionInitBad`, `extensionStaticBad` | covered |
| Conditional conformance | followed | `genericValueOK` | `conditionalBad` | covered |
| Derived conformances (`Equatable`, `Hashable`, `Comparable`, `Codable`) | run the members of every part of the type | `equatableOK`, `comparableOK`, `codableOK` | `derivedEqualBad`, `derivedEnumBad`, `derivedHashBad`, `derivedEncodeBad`, `derivedDecodeBad` | covered |
| Conformances the standard library calls back | `==`, `<`, `hash(into:)`, `init(from:)`, `next()` | `comparableOK`, `codableOK` | `equatableBad`, `comparableBad`, `hashableBad`, `codableBad`, `sequenceMapBad`, `sequenceArrayBad`, `sequencePlusBad` | covered |
| Text conversions | pure by convention, and checked at each conformance (decision 19) | `descriptionOK` | - | covered |
| Generic functions and types, `where` clauses | the bound of the type parameter is the callee | `genericOK`, `whereOK`, `genericValueOK` | `genericBad`, `requirementGenericBad` | covered |
| Associated types | as requirements | `whereOK` | `associatedBad` | covered |
| Opaque and boxed types (`some`, `any`) | as the protocol | `opaqueOK` | `opaqueBad`, `requirementSomeBad` | covered |
| Metatypes and type casting | a cast runs nothing | `castOK`, `metatypeOK` | `castBad` | covered |

## Memory

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| `weak` and `unowned` | a weak reference is state others share | `unownedOK` | `weakBad` | covered |
| `unowned(unsafe)` | `.unsafe` | - | `unownedUnsafeBad` | covered |
| Exclusive access | checked by the compiler and at run time; a violation is a trap | `exclusiveOK` | - | covered |
| Noncopyable types, `consuming`, `borrowing`, `consume` | ownership is no effect; the end of the value runs its `deinit` | `borrowingOK`, `consumeOK` | `noncopyableBad`, `consumingBad` | covered |
| Unsafe pointers, buffers, casts, `Unmanaged` | `.unsafe` | - | `pointerBad`, `pointerReadBad`, `bufferBad`, `bitCastBad`, `unmanagedBad` | covered |
| Reflection | `Mirror` reads any state: `.sharedState` | - | `reflectionBad` | covered |

## Macros, attributes and compilation

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| Macros of the toolchain (`#function`, `#fileID`) | constants | `macroOK` | - | covered |
| Conditional compilation | a branch the build left out is read by name | `conditionalOK` | `conditionalBad` | covered |
| Attributes | listed ones run nothing, any other is `.unknown` | `attributesOK` | `macroAttachedBad` | covered |
| Operator methods: prefix, infix, compound | a source operator is a call | `operatorOK`, `operatorOnValuesOK` | `operatorBad`, `operatorPrefixBad`, `operatorCompoundBad`, `operatorValueBad` | covered |
| Custom operators and precedence groups | as operator methods | `operatorOK` | `operatorCustomBad` | covered |
| Result builders | `buildBlock` and the others run; a builder without source is `.unknown` | `builderOK` | `builtBad`, `builderArgumentBad`, `builderHiddenBad` | covered |
| `callAsFunction` | a call | `callableOK` | `callableBad` | covered |
| `@dynamicMemberLookup` | runs the subscript | `dynamicMemberOK` | `dynamicMemberBad`, `dynamicKeyPathBad` | covered |
| `@dynamicCallable` | runs `dynamicallyCall` | `dynamicCallOK` | `dynamicCallBad` | covered |
| C functions | the platform's C library is catalogued, any other is `.unknown` | - | `foreignBad` | covered |

## Swift 6.2 and later (read by syntax in the tests)

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| `InlineArray` and integer generic parameters | pure | `inlineArrayOK`, `integerParameterOK` | `inlineArrayBad` | covered |
| `Span` and nonescapable types | bounds are checked: pure | `spanOK` | `spanBad` | covered |
| `@concurrent`, `nonisolated(nonsending)`, `sending` | isolation is no effect | `concurrentOK`, `nonsendingOK`, `sendingOK` | `concurrentBad`, `nonsendingBad` | covered |
| `Task.immediate`, `isolated deinit`, isolated conformances | as the plain forms | - | `immediateBad`, `isolatedDeinitBad`, `isolatedConformanceBad` | covered |
| Raw identifiers and `unsafe` expressions | read through | `unsafeWordOK` | `rawNameBad`, `unsafeWordBad` | covered |
| Key paths to methods (`\.advanced(by: 1)`, `\.advanced(by:)`) | the method and its arguments are charged where the key path is written | `keyPathCallOK`, `keyPathLibraryOK` | `keyPathCallBad`, `keyPathArgumentBad`, `keyPathMethodBad`, `keyPathBareBad`, `keyPathTypeBad`, `keyPathMissingBad` | covered |
| `yielding borrow`, `yielding mutate`, `borrow` and `mutate` accessors | as getter and setter | `borrowOK`, `mutateOK` | `borrowBad`, `borrowOlderBad`, `mutateBad` | covered |

## Code that macros write

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| Freestanding macros (`#name`) | read from the expansions that a debug build saves (decision 29); without an index or a saved expansion `.unknown`, as in the two rows below | `macroExpressionOK`, `macroNestedOK`, `macroDeclarationOK` | `macroExpressionBad`, `macroNestedBad`, `macroDeclarationBad`, `macroUnsavedBad`, `macroBad` | covered |
| Attached macros that write bodies and accessors | as freestanding macros | `macroBodyOK`, `macroAccessorOK` | `macroBodyBad`, `macroAccessorBad` | covered |
| Attached macros that add members, functions beside a declaration, and extensions | as freestanding macros | `macroMemberOK` | `macroMemberBad`, `macroPeerBad`, `macroExtensionBad`, `macroMembersBad` | covered |

## Objective-C messages

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| `#selector` and `perform(#selector(Window.close))` | the method is charged where it is named; `perform` runs it, or an override, when the object is a `Window` (decision 30) | `selectorOK`, `messageOK`, `messageRenamedOK`, `messageLabelOK`, `selfMessageOK`, `explicitSelfOK` | `selectorBad`, `messageBad`, `messageLabelBad`, `messageArgumentBad`, `messageOverrideBad`, `selfMessageBad`, `otherObjectBad`, `inheritedNameBad`, `blockMessageBad`, `delayedMessageBad` | covered |

## Open

| Feature | Treatment | Must pass | Must be rejected | Status |
|---|---|---|---|---|
| Messages and keys named by a value (`perform(name)`, `value(forKey:)`) | `.unknown`: the name is data, so what runs shows only when the program does | - | `passedSelectorBad`, `namedSelectorBad`, `keyBad`, `setKeyBad` | open |

## Limits

These hold for every function, `@Pure` included. They are not effects in sanctuary's sense, and the trust report counts
on them.

- **Traps.** `x!`, `a[i]`, integer overflow, `fatalError` and a failed precondition stop the program (`trapsOK`). A pure
  function may trap.
- **Termination.** A pure function may run forever (`runsForeverOK`) or run out of memory.
- **Time and memory use** are not effects.
- **Text conversions** are pure by convention (decision 19), and **catalog** entries, `assume:` entries and
  `unchecked` annotations are trusted (decision 17).

A contract verifier closes the first two: it proves that a function finishes, that no operation in it traps and that
its result meets a contract, while sanctuary shows that the result depends on nothing but the arguments.
