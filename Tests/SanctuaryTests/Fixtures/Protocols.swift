import Foundation

protocol Clocky {
    @Pure
    func tick() -> Int
    @Effects(.clock)
    func now() -> Int
    func untracked() -> Int
}

struct Good: Clocky {
    func tick() -> Int { 1 }
    func now() -> Int { Int(Date().timeIntervalSince1970) }
    func untracked() -> Int { 2 }
}

struct Bad: Clocky {
    func tick() -> Int { Int(Date().timeIntervalSince1970) }
    func now() -> Int { 0 }
    func untracked() -> Int { 0 }
}

@Pure
func useIt(_ c: Clocky) -> Int { c.tick() }

@Pure
func useNow(_ c: Clocky) -> Int { c.now() }

@Pure
func useUntracked(_ c: Clocky) -> Int { c.untracked() }
