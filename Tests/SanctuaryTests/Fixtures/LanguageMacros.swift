// Code that macros write, read from the expansions that a debug build saves. The macros are those of `MacroHarness`:
// each writes the code in its argument. Without an index there is nothing to read: `.unknown`.

func macroExpressionOK() -> Int { #write("abs(1)") }  // expect[index]: pure; expect[syntactic]: unknown
func macroExpressionBad() -> Int { #write("loud(1)") }  // expect[index]: log; expect[syntactic]: unknown
func macroNestedOK() -> Int { #write("#again(\"abs(1)\")") }  // expect[index]: pure; expect[syntactic]: unknown
func macroNestedBad() -> Int { #write("#again(\"loud(1)\")") }  // expect[index]: log; expect[syntactic]: unknown

@Body("{ return n }")
func macroBodyOK(_ n: Int) -> Int { n }  // expect[index]: pure; expect[syntactic]: unknown
@Body("{ return loud(n) }")
func macroBodyBad(_ n: Int) -> Int { n }  // expect[index]: log; expect[syntactic]: unknown

enum Written {
    enum Quiet { #declare("static func made() -> Int { 1 }") }
    enum Loud { #declare("static func made() -> Int { loud(1) }") }
    struct Read {
        @Accessor("get { 1 }") var quiet: Int
        @Accessor("get { loud(1) }") var noisy: Int
    }
    @Member("func quiet() -> Int { 1 }; func noisy() -> Int { loud(1) }") struct Added {}
    enum Twins {
        @Peer("static func twin() -> Int { loud(1) }") static func one() -> Int { 1 }
    }
    @Extend("extension Written.Greeter: Greets { func greet() -> Int { loud(1) } }") struct Greeter {}
}
func macroDeclarationOK() -> Int { Written.Quiet.made() }  // expect[index]: pure; expect[syntactic]: unknown
func macroDeclarationBad() -> Int { Written.Loud.made() }  // expect[index]: log; expect[syntactic]: unknown
func macroAccessorOK(_ r: Written.Read) -> Int { r.quiet }  // expect[index]: pure; expect[syntactic]: unknown
func macroAccessorBad(_ r: Written.Read) -> Int { r.noisy }  // expect[index]: log; expect[syntactic]: unknown
func macroMemberOK(_ a: Written.Added) -> Int { a.quiet() }  // expect[index]: pure; expect[syntactic]: unknown
func macroMemberBad(_ a: Written.Added) -> Int { a.noisy() }  // expect[index]: log; expect[syntactic]: unknown
func macroPeerBad() -> Int { Written.Twins.twin() }  // expect[index]: log; expect[syntactic]: unknown
func macroExtensionBad(_ g: Written.Greeter) -> Int { g.greet() }  // expect[index]: log; expect[syntactic]: unknown

// The compiler does not save the expansion in a default argument.
func macroUnsavedBad(_ n: Int = #write("abs(1)")) -> Int { n }  // expect: unknown
