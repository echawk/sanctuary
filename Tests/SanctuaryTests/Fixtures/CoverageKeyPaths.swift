import Foundation

// A key path reads a property whenever it is applied. Its getter is charged where the key path is written.

struct Person {
    var name: String
    var age: Int {  // expect: clock
        _ = Date()
        return 3
    }
    var plain: Int { 1 }  // expect: pure
}

func namesOf(_ ps: [Person]) -> [String] { ps.map(\.name) }  // expect: pure
func agesOf(_ ps: [Person]) -> [Int] { ps.map(\.age) }  // expect: clock
func plainsOf(_ ps: [Person]) -> [Int] { ps.map(\.plain) }  // expect: pure
func readsKP(_ p: Person) -> Int { p[keyPath: \Person.age] }  // expect: clock
func kpPlain() -> KeyPath<Person, Int> { \.plain }  // expect: pure
func kpAge() -> KeyPath<Person, Int> { \.age }  // expect: clock
func appliesKP(_ p: Person, _ kp: KeyPath<Person, Int>) -> Int { p[keyPath: kp] }  // expect: pure
func sortsByKey(_ ps: [Person]) -> [Person] { ps.sorted { $0.plain < $1.plain } }  // expect: pure
