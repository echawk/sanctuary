import Foundation

@Pure
func stamp() -> Date { Date() }

@Pure
func fixed() -> Date { Date(timeIntervalSince1970: 0) }
