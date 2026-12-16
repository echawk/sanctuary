struct Quantity {
    var amount: Int
    var unit: String
}

@Pure
func add(_ a: Int, _ b: Int) -> Int { a + b }

@Pure
func doubled(_ xs: [Int]) -> [Int] { xs.map { $0 * 2 }.filter { $0 > 1 } }

@Pure
func convert(_ q: Quantity) -> Quantity {
    Quantity(amount: add(q.amount, 1), unit: q.unit.lowercased())
}
