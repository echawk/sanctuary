import Foundation

// A safe API over raw memory: the pattern `contain_unsafe: dependencies` trusts. The caller passes an array and
// gets an integer back; the pointer never leaves the function.

public func byteSum(_ bytes: [UInt8]) -> Int {
    bytes.withUnsafeBytes { raw in raw.count + Int(raw[0]) }
}

public func byteSumMiddle(_ bytes: [UInt8]) -> Int { byteSum(bytes) }

/// Wraps raw memory and also reads the clock: only the clock may reach callers.
public func byteSumStamped(_ bytes: [UInt8]) -> Date {
    _ = byteSum(bytes)
    return Date()
}
