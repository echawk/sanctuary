var counter = 0
let limit = 10

enum Registry {
    static var cache: [String: Int] = [:]
    static let name = "r"
    static var computed: Int { 3 }
}

@Pure
func bump() { counter += 1 }

@Pure
func readLimit() -> Int { limit }

@Pure
func fill() { Registry.cache["a"] = 1 }

@Pure
func shadowed(counter: Int) -> Int { counter + 1 }

@Pure
func readComputed() -> Int { Registry.computed + Registry.name.count }

struct Holder { var counter = 0 }

let scratchTable: [String: Int] = {
    var scratch = 0
    scratch += 1
    return [:]
}()

@Pure
func memberNamedLikeGlobal(_ h: Holder) -> Int { h.counter + scratchTable.count }

@Pure
func readsClosureLocalName(scratch: Int) -> Int { scratch }
