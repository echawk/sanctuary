import Foundation

func inner() -> Double { Date().timeIntervalSince1970 }
func middle() -> Double { inner() + 1 }

@Pure
func outer() -> Double { middle() * 2 }
