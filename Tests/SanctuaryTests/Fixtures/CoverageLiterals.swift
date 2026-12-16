import Foundation

// Strings, regexes and unsafe memory.

func multiline(_ a: Int) -> String {  // expect: pure
    """
    value: \(a)
    """
}
func rawString(_ a: Int) -> String { #"raw \#(a) \n"# }  // expect: pure
func regexLiteral(_ s: String) -> Bool { s.contains(#/\d+/#) }  // expect: pure
func regexMatch(_ s: String) -> String? { s.firstMatch(of: #/(\d+)/#).map { String($0.1) } }  // expect: pure
func regexReplace(_ s: String) -> String { s.replacing(#/\s+/#, with: " ") }  // expect: pure
func regexWhole(_ s: String) -> Bool { s.wholeMatch(of: #/[a-z]+/#) != nil }  // expect: pure
func regexType() -> Regex<AnyRegexOutput>? { try? Regex("a+") }  // expect: pure
func tryForms() -> Int { (try? Int("1", radix: 10)) ?? 0 }  // expect: pure
func resultType() -> Int { (try? Result { 2 }.get()) ?? 0 }  // expect: pure

func bytesOf(_ x: UInt32) -> [UInt8] { withUnsafeBytes(of: x) { Array($0) } }  // expect: unsafe
func castIt(_ x: Int) -> UInt { unsafeBitCast(x, to: UInt.self) }  // expect: unsafe
func allocates() {  // expect: unsafe
    let p = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    p.initialize(to: 1)
    p.deallocate()
}
