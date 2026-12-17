import FixtureDep
import Foundation

@Pure func pureWrapsSafe() -> Int { byteSum([1, 2, 3]) }

@Pure func pureWrapsSafeViaMiddle() -> Int { byteSumMiddle([1]) }

@Pure func pureWrapsSafeAndClock() -> Date { byteSumStamped([1]) }

@Pure func pureOwnUnsafe(_ bytes: [UInt8]) -> Int { bytes.withUnsafeBytes { $0.count } }

func unannotatedWrapsSafe() -> Int { byteSum([1]) }
func unannotatedOuter() -> Int { unannotatedWrapsSafe() }
