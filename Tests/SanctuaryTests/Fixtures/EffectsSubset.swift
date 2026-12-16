import Foundation

@Effects(.db)
func loadRows() -> [Int] { [] }

@Effects(.db, .clock)
func consume() -> Int {
    _ = Date()
    return loadRows().count
}

@Effects(.db)
func tooMuch() -> Int {
    _ = Date()
    return loadRows().count
}
